// Starts CPython inside the app and calls into it, as CPython's guide to Python on iOS describes. The `_muskey` module
// is built in here: Python reaches the app's JavaScriptCore, its log and its downloads through it.
#include "PythonBridge.h"

#include <Python/Python.h>
#include <stdlib.h>
#include <string.h>

static MuskeyPythonCallbacks callbacks;

// MARK: The _muskey module

static PyObject *muskey_run_js(PyObject *self, PyObject *args) {
    const char *script;
    if (!PyArg_ParseTuple(args, "s", &script)) return NULL;
    if (!callbacks.runJS) {
        PyErr_SetString(PyExc_RuntimeError, "the app has no JavaScript engine");
        return NULL;
    }
    char *result;
    // The script's text belongs to the arguments, which outlive the call, so other Python threads can run meanwhile.
    Py_BEGIN_ALLOW_THREADS
    result = callbacks.runJS(script);
    Py_END_ALLOW_THREADS
    if (!result) {
        PyErr_SetString(PyExc_RuntimeError, "JavaScriptCore returned nothing");
        return NULL;
    }
    PyObject *value = PyUnicode_FromString(result);
    free(result);
    return value;
}

static PyObject *muskey_log(PyObject *self, PyObject *args) {
    const char *text;
    if (!PyArg_ParseTuple(args, "s", &text)) return NULL;
    if (callbacks.log) callbacks.log(text);
    Py_RETURN_NONE;
}

static PyObject *muskey_progress(PyObject *self, PyObject *args) {
    const char *job;
    double done, total;
    if (!PyArg_ParseTuple(args, "sdd", &job, &done, &total)) return NULL;
    if (callbacks.progress) callbacks.progress(job, done, total);
    Py_RETURN_NONE;
}

static PyObject *muskey_cancelled(PyObject *self, PyObject *args) {
    const char *job;
    if (!PyArg_ParseTuple(args, "s", &job)) return NULL;
    return PyBool_FromLong(callbacks.cancelled ? callbacks.cancelled(job) : 0);
}

static PyMethodDef muskey_methods[] = {
    {"run_js", muskey_run_js, METH_VARARGS, "Runs a script in JavaScriptCore and returns what it logged, as JSON."},
    {"log", muskey_log, METH_VARARGS, "Writes a line to the app's log."},
    {"progress", muskey_progress, METH_VARARGS, "Reports how much of a job's download is done."},
    {"cancelled", muskey_cancelled, METH_VARARGS, "Whether the app ended a job's download."},
    {NULL, NULL, 0, NULL},
};

static struct PyModuleDef muskey_module = {PyModuleDef_HEAD_INIT, "_muskey", NULL, -1, muskey_methods};

static PyObject *PyInit__muskey(void) { return PyModule_Create(&muskey_module); }

// MARK: Starting

static char *copy_text(const char *text) {
    size_t length = strlen(text) + 1;
    char *copy = malloc(length);
    memcpy(copy, text, length);
    return copy;
}

static char *failure(const char *step, PyStatus status) {
    char buffer[512];
    snprintf(buffer, sizeof(buffer), "%s: %s", step, status.err_msg ? status.err_msg : "unknown error");
    return copy_text(buffer);
}

char *muskey_python_start(const char *home, const char *const *paths, int count, MuskeyPythonCallbacks given) {
    callbacks = given;

    PyPreConfig preconfig;
    PyPreConfig_InitIsolatedConfig(&preconfig);
    preconfig.utf8_mode = 1;
    PyStatus status = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(status)) return failure("pre-initializing", status);

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    // The app's files are signed and can't change, and the bytecode in the app was compiled when it was built.
    config.write_bytecode = 0;
    // The app handles its own signals.
    config.install_signal_handlers = 0;
    // `site` would only add folders that an app doesn't have.
    config.site_import = 0;
    config.buffered_stdio = 0;
    config.use_system_logger = 1;

    status = PyConfig_SetBytesString(&config, &config.home, home);
    if (PyStatus_Exception(status)) goto failed;
    config.module_search_paths_set = 1;
    for (int i = 0; i < count; i++) {
        wchar_t *path = Py_DecodeLocale(paths[i], NULL);
        if (!path) {
            PyConfig_Clear(&config);
            return copy_text("a path couldn't be decoded");
        }
        status = PyWideStringList_Append(&config.module_search_paths, path);
        PyMem_RawFree(path);
        if (PyStatus_Exception(status)) goto failed;
    }

    if (PyImport_AppendInittab("_muskey", PyInit__muskey) != 0) {
        PyConfig_Clear(&config);
        return copy_text("the _muskey module couldn't be added");
    }

    status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return failure("initializing", status);
    // The thread that started Python lets go of it, and every call takes it from whichever thread it runs on.
    PyEval_SaveThread();
    return NULL;

failed:
    PyConfig_Clear(&config);
    return failure("configuring", status);
}

// MARK: Calling

/// The exception that is raised now, as `{"error": "Type: message", "kind": "python"}`.
static char *exception_json(void) {
    PyObject *exception = PyErr_GetRaisedException();
    PyObject *text = exception ? PyObject_Str(exception) : NULL;
    const char *type = exception ? Py_TYPE(exception)->tp_name : "Error";
    const char *message = text ? PyUnicode_AsUTF8(text) : NULL;
    char *answer = NULL;
    PyObject *json = PyImport_ImportModule("json");
    if (json) {
        PyObject *line = PyUnicode_FromFormat("%s: %s", type, message ? message : "");
        PyObject *dict = Py_BuildValue("{s:O,s:s}", "error", line ? line : Py_None, "kind", "python");
        PyObject *dumped = dict ? PyObject_CallMethod(json, "dumps", "O", dict) : NULL;
        if (dumped) answer = copy_text(PyUnicode_AsUTF8(dumped));
        Py_XDECREF(dumped);
        Py_XDECREF(dict);
        Py_XDECREF(line);
        Py_DECREF(json);
    }
    PyErr_Clear();
    Py_XDECREF(text);
    Py_XDECREF(exception);
    return answer ? answer : copy_text("{\"error\": \"Python failed\", \"kind\": \"python\"}");
}

char *muskey_python_call(const char *module, const char *function, const char *argument) {
    PyGILState_STATE gil = PyGILState_Ensure();
    char *answer = NULL;
    PyObject *imported = PyImport_ImportModule(module);
    if (imported) {
        PyObject *result = PyObject_CallMethod(imported, function, "s", argument);
        if (result && PyUnicode_Check(result)) {
            const char *text = PyUnicode_AsUTF8(result);
            answer = text ? copy_text(text) : NULL;
        }
        Py_XDECREF(result);
        Py_DECREF(imported);
    }
    if (!answer) answer = exception_json();
    PyGILState_Release(gil);
    return answer;
}
