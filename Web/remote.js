// The web remote of Muskey. The Mac always plays: a song of Recents or a link is played there, and the song view shows
// the song that the Mac plays, with the HUD's key row, tempo and instruments, a transport, and the notes of the notes
// window. Output picks where it is heard: the Mac, or this phone, which then gets the Mac's output as a live stream
// played with Web Audio, so every change is heard on the phone as it is on the Mac.
(() => {
    "use strict";

    const $ = (id) => document.getElementById(id);
    const symbol = (name) => `url(/api/symbol/${name})`;
    const mod = (n, m) => ((n % m) + m) % m;

    // MARK: Scrolling titles

    /**
     * A title or an artist on one line that is too long for its place scrolls sideways, as on the iPhone, so that it
     * can be read whole. It rests at its start for a moment, then scrolls at a steady reading speed until a copy that
     * follows it reaches the start, and rests again. Every `.song-title` and `.song-artist` on one line is watched, in
     * the rows that the page adds later as well, and checked again when its width changes. With reduced motion,
     * nothing scrolls and the text is cut at its end.
     */
    const MARQUEE_GAP = 40, MARQUEE_SPEED = 32, MARQUEE_REST = 2500, MARQUEE_FADE = 16;
    const marqueeChecks = new Set();
    let marqueeFrame = 0;
    const marqueeSizes = new ResizeObserver((entries) => entries.forEach((entry) => checkMarquee(entry.target)));
    /** The lines that are on screen. A line out of view, like a row further down a long list, rests until it comes
     * into view, so a list of long names doesn't scroll every row. */
    const marqueeShown = new WeakSet();
    const marqueeViews = new IntersectionObserver((entries) => {
        for (const entry of entries) {
            if (entry.isIntersecting) marqueeShown.add(entry.target);
            else marqueeShown.delete(entry.target);
        }
    });
    const isMarqueeLine = (element) => element instanceof HTMLElement && element.matches(".song-title, .song-artist");

    /** Sets the text of a line that may scroll, leaving it alone when it already shows that text, so that a state
     * that comes every second doesn't start its scroll over. */
    function setText(element, text) {
        if ((element.dataset.marquee ?? element.textContent) === text) return;
        element.textContent = text;
    }

    function checkMarquee(element) {
        marqueeChecks.add(element);
        marqueeFrame ||= requestAnimationFrame(() => {
            marqueeFrame = 0;
            const checks = [...marqueeChecks];
            marqueeChecks.clear();
            checks.forEach(drawMarquee);
        });
    }

    function drawMarquee(element) {
        const scroll = element.querySelector(":scope > .marquee-text");
        const text = scroll ? element.dataset.marquee : element.textContent;
        const natural = scroll ? scroll.firstElementChild.offsetWidth : element.scrollWidth;
        const box = element.clientWidth;
        const long = box > 0 && natural > box + 1 && getComputedStyle(element).whiteSpace === "nowrap"
            && !matchMedia("(prefers-reduced-motion: reduce)").matches;
        if (long === Boolean(scroll)) return;
        if (!long) {
            resetMarquee(element);
            element.textContent = text;
            return;
        }
        const copy = () => Object.assign(document.createElement("span"), { textContent: text });
        const moving = Object.assign(document.createElement("span"), { className: "marquee-text" });
        const second = copy();
        second.setAttribute("aria-hidden", "true");
        moving.append(copy(), second);
        element.dataset.marquee = text;
        element.classList.add("marquee");
        element.replaceChildren(moving);
        const length = moving.firstElementChild.offsetWidth + MARQUEE_GAP;
        scrollMarquee(element, moving, length);
    }

    /** Rests, scrolls one length, and starts again where the copy was, until the line goes away or gets another text.
     * Each scroll is one animation, so nothing is drawn while the line rests. The leading edge fades in as the text
     * leaves its start and goes away as the copy reaches it. */
    async function scrollMarquee(element, moving, length) {
        const token = (element.marqueeToken = {});
        const current = () => element.marqueeToken === token && moving.isConnected;
        const duration = (length / MARQUEE_SPEED) * 1000;
        const edge = Math.min(0.5, (MARQUEE_FADE / MARQUEE_SPEED) * 1000 / duration);
        while (current()) {
            await new Promise((resolve) => setTimeout(resolve, MARQUEE_REST));
            if (!current()) return;
            if (!marqueeShown.has(element)) continue;
            element.animate([
                { "--marquee-lead": 0, offset: 0 },
                { "--marquee-lead": 1, offset: edge },
                { "--marquee-lead": 1, offset: 1 - edge },
                { "--marquee-lead": 0, offset: 1 },
            ], { duration });
            const scroll = moving.animate([{ translate: "0px 0" }, { translate: `${-length}px 0` }], { duration });
            await scroll.finished.catch(() => {});
        }
    }

    /** A line that scrolled got a new text from the page: it starts again as a plain line. */
    function resetMarquee(element) {
        if (!element.dataset.marquee) return;
        delete element.dataset.marquee;
        element.classList.remove("marquee");
        element.marqueeToken = null;
        element.getAnimations().forEach((animation) => animation.cancel());
    }

    function watchMarquee(element) {
        marqueeSizes.observe(element);
        marqueeViews.observe(element);
        checkMarquee(element);
    }

    new MutationObserver((mutations) => {
        for (const mutation of mutations) {
            const target = mutation.target instanceof HTMLElement ? mutation.target : mutation.target.parentElement;
            const line = target?.closest(".song-title, .song-artist");
            // The page's own change, not the scroll that drawMarquee set up.
            if (line && !line.querySelector(":scope > .marquee-text")) {
                resetMarquee(line);
                watchMarquee(line);
            }
            for (const node of mutation.addedNodes) {
                if (!(node instanceof HTMLElement)) continue;
                if (isMarqueeLine(node)) watchMarquee(node);
                node.querySelectorAll(".song-title, .song-artist").forEach(watchMarquee);
            }
            // A list that is drawn again drops its old rows, which stop being watched.
            for (const node of mutation.removedNodes) {
                if (!(node instanceof HTMLElement) || node.isConnected) continue;
                const lines = [...node.querySelectorAll(".song-title, .song-artist")];
                if (isMarqueeLine(node)) lines.push(node);
                for (const line of lines) {
                    marqueeSizes.unobserve(line);
                    marqueeViews.unobserve(line);
                }
            }
        }
    }).observe(document.documentElement, { childList: true, subtree: true, characterData: true });
    document.querySelectorAll(".song-title, .song-artist").forEach(watchMarquee);

    // The stems in the order of the HUD, with its symbols, and the tone of each orb in OKLCH in dark and light mode, as
    // in the iPhone app and the Mac HUD.
    const STEMS = [
        { name: "bass", label: "Bass", symbol: "hifispeaker.fill", dark: [0.515, 0.217, 42.7], light: [0.865, 0.1996, 42.7] },
        { name: "drums", label: "Drums", symbol: "metronome.fill", dark: [0.61, 0.126, 36], light: [0.96, 0.1159, 36] },
        { name: "guitar", label: "Guitar", symbol: "guitars.fill", dark: [0.49, 0.136, 119.2], light: [0.84, 0.1251, 119.2] },
        { name: "piano", label: "Piano", symbol: "pianokeys", dark: [0.415, 0.15, 275.2], light: [0.765, 0.138, 275.2] },
        { name: "vocals", label: "Vocals", symbol: "music.mic", dark: [0.68, 0.193, 7.5], light: [1, 0.1776, 7.5] },
        { name: "winds", label: "Winds", symbol: "wind", dark: [0.53, 0.152, 95.2], light: [0.88, 0.1398, 95.2] },
        { name: "other", label: "Other", symbol: "music.quarternote.3", dark: [0.56, 0.043, 7.5], light: [0.91, 0.0396, 7.5] },
    ].map((stem) => ({ ...stem, hue: stem.dark[2] }));

    /// An OKLCH colour as sRGB, with each channel clipped as the iPhone app clips it, so the colours match the app on
    /// any screen. CSS's oklch() maps a vivid colour into the screen's wider gamut instead.
    function srgb(l, c, h, alpha = 1) {
        const a = c * Math.cos((h * Math.PI) / 180), b = c * Math.sin((h * Math.PI) / 180);
        const l_ = l + 0.3963377774 * a + 0.2158037573 * b, m_ = l - 0.1055613458 * a - 0.0638541728 * b, s_ = l - 0.0894841775 * a - 1.291485548 * b;
        const L = l_ * l_ * l_, M = m_ * m_ * m_, S = s_ * s_ * s_;
        const channels = [4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S, -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S, -0.0041960863 * L - 0.7034186147 * M + 1.707614701 * S]
            .map((x) => { const v = Math.max(0, Math.min(1, x)); return Math.round(255 * (v <= 0.0031308 ? 12.92 * v : 1.055 * Math.pow(v, 1 / 2.4) - 0.055)); });
        return `rgb(${channels.join(" ")} / ${alpha})`;
    }

    /// The volume ring: at 100% the palette's ring (lightness 0.67, chroma 0.1), towards a dim grey at 0% and towards
    /// white with no chroma at 150%. Light mode mirrors the lightness, so a louder ring gets darker there.
    function ringColor(stem, volume, dark) {
        const v = Math.min(1.5, Math.max(0, volume));
        const lightness = v <= 1 ? 0.45 + 0.22 * v : 0.67 + (0.33 * (v - 1)) / 0.5;
        const chroma = v <= 1 ? 0.05 + 0.05 * v : 0.1 * (1 - (v - 1) / 0.5);
        return srgb(dark ? lightness : 1.12 - lightness, chroma, stem.hue);
    }

    // MARK: Keys, as DetectedKey names and moves them

    const MAJOR = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"];
    const MINOR = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"];
    const LETTERS = { C: 0, D: 2, E: 4, F: 5, G: 7, A: 9, B: 11 };

    function parseKey(code) {
        const match = /^([A-G])([#b♯♭]?)(m?)$/.exec(code || "");
        if (!match) return null;
        const accidental = match[2] === "#" || match[2] === "♯" ? 1 : match[2] ? -1 : 0;
        return { pitch: mod(LETTERS[match[1]] + accidental, 12), minor: match[3] === "m" };
    }
    const transpose = (key, by) => ({ pitch: mod(key.pitch + by, 12), minor: key.minor });
    const relativeOf = (key) => ({ pitch: mod(key.pitch + (key.minor ? 3 : 9), 12), minor: !key.minor });
    const tonic = (key) => (key.minor ? MINOR : MAJOR)[key.pitch];
    const ascii = (key) => tonic(key).replace("♯", "#").replace("♭", "b") + (key.minor ? "m" : "");
    /** A shift folded into the row's columns, from −6 to 5. */
    const fold = (shift) => mod(shift + 6, 12) - 6;
    /** Steps on the circle of fifths: 1 for a fourth or a fifth, 2 for a whole step. */
    const harmony = (semitones) => {
        const steps = mod(semitones * 7, 12);
        return Math.min(steps, 12 - steps);
    };
    const signed = (n) => (n > 0 ? `+${n}` : `${n}`);
    /** A shift as the HUD writes it, with a real minus sign. */
    const shown = (n) => (n < 0 ? `−${-n}` : signed(n));
    const clock = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
    const heardOf = (key, by, other) => (other ? relativeOf(transpose(key, by)) : transpose(key, by));

    /** The tonic with its sharp or flat faded, and a small m for minor, as the HUD writes a key. */
    function keyName(key) {
        const span = document.createElement("span");
        span.className = "kn";
        for (const character of tonic(key)) {
            const part = document.createElement("span");
            if ("♯♭".includes(character)) part.className = "acc";
            part.textContent = character;
            span.append(part);
        }
        if (key.minor) {
            const m = document.createElement("span");
            m.className = "m";
            m.textContent = "m";
            span.append(m);
        }
        return span;
    }

    function pill(content, className = "") {
        const span = document.createElement("span");
        span.className = `pill ${className}`;
        span.append(content);
        return span;
    }

    function icon(name) {
        const span = document.createElement("span");
        span.className = "icon";
        span.style.setProperty("--symbol", symbol(name));
        return span;
    }

    /** A cover, or a note on a plain tile when the song has none or its picture doesn't load. */
    function cover(source, large = false) {
        const placeholder = () => {
            const tile = document.createElement("span");
            tile.className = `cover empty${large ? " large" : ""}`;
            tile.append(icon("music.note"));
            return tile;
        };
        if (!source) return placeholder();
        const image = document.createElement("img");
        image.className = `cover${large ? " large" : ""}`;
        image.alt = "";
        image.decoding = "async";
        image.onerror = () => image.replaceWith(placeholder());
        image.src = source;
        return image;
    }

    // MARK: Requests

    /** A line in Muskey's log on the Mac, for what goes wrong on the phone, where nobody can read the console. A failure
     * is logged as an error, which macOS keeps on disk; `level` is "info" or "debug" for anything else. */
    function report(message, level = "error") {
        fetch("/api/log", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ message: String(message), level }) }).catch(() => {});
    }
    addEventListener("error", (event) => report(`script error: ${event.message} at ${event.filename}:${event.lineno}`));
    // The page doesn't zoom (touch-action in the CSS), but Safari on iOS zooms on its own gesture events regardless.
    for (const type of ["gesturestart", "gesturechange"]) document.addEventListener(type, (event) => event.preventDefault(), { passive: false });
    addEventListener("unhandledrejection", (event) => report(`unhandled: ${event.reason?.message || event.reason}`));

    // MARK: Installed app

    // Installed from the Home Screen. `display-mode: standalone` is false inside an installed iOS app, so
    // navigator.standalone counts too, which only iOS sets.
    const standalone = navigator.standalone === true || matchMedia("(display-mode: standalone)").matches;
    if (standalone) document.documentElement.dataset.standalone = "";

    // WebKit doesn't set env(safe-area-inset-*) until the viewport geometry changes, so an installed app's cold launch
    // reads 0 and the transport slides under the home indicator. A probe measures them instead, and the CSS keeps
    // env() for every other browser.
    const measureInset = (side) => {
        const probe = document.createElement("div");
        probe.style.cssText = `position:fixed;top:0;left:0;visibility:hidden;pointer-events:none;width:0;height:env(safe-area-inset-${side}, 0px)`;
        document.body.append(probe);
        const value = probe.offsetHeight;
        probe.remove();
        return value;
    };
    const syncInsets = () => {
        const insets = { top: measureInset("top"), bottom: measureInset("bottom") };
        for (const [side, value] of Object.entries(insets)) document.documentElement.style.setProperty(`--safe-${side}`, `${value}px`);
        return insets;
    };
    // Flipping viewport-fit for a frame counts as the geometry change that WebKit waits for. Zero can also be the
    // truth (a phone without a notch), so it only nudges and measures again.
    if (Object.values(syncInsets()).every((value) => value === 0) && standalone) {
        const meta = document.querySelector('meta[name="viewport"]');
        const original = meta?.getAttribute("content") || "";
        if (original.includes("viewport-fit=cover")) {
            meta.setAttribute("content", original.replace("viewport-fit=cover", "viewport-fit=auto"));
            requestAnimationFrame(() => meta.setAttribute("content", original));
            setTimeout(syncInsets, 120);
            setTimeout(syncInsets, 600);
        }
    }
    addEventListener("orientationchange", () => setTimeout(syncInsets, 300));
    screen.orientation?.addEventListener("change", () => setTimeout(syncInsets, 300));
    // A cold launch can give the first reading before the app has its final size, as Cling's page found.
    addEventListener("resize", syncInsets);
    addEventListener("pageshow", syncInsets);

    // The offline page of the installed app needs HTTPS, which the Mac serves only on its Tailscale name.
    if (location.protocol === "https:" && "serviceWorker" in navigator) navigator.serviceWorker.register("/sw.js").catch(() => {});

    // The tests on a simulator open the page with ?testmute, which keeps the stream at zero volume, so that the Mac
    // running the simulator stays quiet. iOS decides whether the sound may start before the volume matters.
    const testMute = (() => {
        try {
            if (new URLSearchParams(location.search).has("testmute")) sessionStorage.setItem("testmute", "1");
            return sessionStorage.getItem("testmute") === "1";
        } catch {
            return false;
        }
    })();

    /** What a person reads when the Mac didn't answer a request in time, in place of the browser's own words for it
     * ("Load failed", "Failed to fetch", "The operation was aborted"). */
    const UNREACHABLE = "The Mac doesn't answer";

    /** An error from the Mac as the start of a sentence, keeping the names that are written in lowercase. */
    const capitalized = (text) => (/^(yt-dlp|ffmpeg|i[A-Z])/.test(text) ? text : text.charAt(0).toUpperCase() + text.slice(1));

    async function api(path, body, timeout = 10000) {
        let response;
        // A Mac that sleeps answers nothing, and the browser would wait a minute before it gives up.
        const gaveUp = new AbortController();
        const timer = setTimeout(() => gaveUp.abort(), timeout);
        try {
            response = await fetch(path, body === undefined ? { cache: "no-store", signal: gaveUp.signal } : {
                method: "POST",
                headers: { "Content-Type": "application/json" },
                body: JSON.stringify(body),
                signal: gaveUp.signal,
            });
        } catch (error) {
            if (!path.startsWith("/api/state") && !offlineSince) report(`${path} unreachable: ${error.message}`);
            throw new Error(UNREACHABLE);
        } finally {
            clearTimeout(timer);
        }
        if (!response.ok) {
            let text = (await response.text().catch(() => "")).trim();
            // A proxy in front of the Mac answers with a whole page, which can't show in an error line.
            if (!text || text.startsWith("<")) text = `The Mac answered ${response.status} ${response.statusText}`.trim();
            // The pairing link was reset on the Mac: the page that asks for the new one shows.
            if (response.status === 403 && text.includes("paired")) location.replace("/");
            report(`${path} answered ${response.status}: ${text}`);
            throw new Error(capitalized(text));
        }
        return response.status === 204 ? null : response.json();
    }

    /** Asks how a job goes until it is done, showing its progress in `button`, and gives its last answer. */
    async function follow(job, button) {
        const token = {};
        if (button) button.token = token;
        while (!job.done) {
            // A job stopped from the page draws no more progress on its button.
            if (button && button.token !== token) throw new Error("Stopped");
            if (button) progress(button, job.progress);
            await new Promise((resolve) => setTimeout(resolve, 400));
            if (button && button.token !== token) throw new Error("Stopped");
            job = await api(`/api/job/${job.job}`);
        }
        if (button && button.token !== token) throw new Error("Stopped");
        if (button) progress(button, null);
        if (job.error) {
            report(`job failed: ${job.error}`);
            throw new Error(capitalized(job.error));
        }
        return job;
    }

    /** A job's progress as a fill inside the button that started it, or a moving shine while its share is unknown. */
    function progress(button, share) {
        button.classList.toggle("working", share !== null);
        button.classList.toggle("unknown", share === undefined);
        button.style.setProperty("--done", share == null ? "0%" : `${Math.round(share * 100)}%`);
    }

    /** A failed action: its button turns red and reads Retry, and the error shows under it. */
    function fail(button, line, error) {
        const label = button.querySelector(".label-text") || button;
        if (!button.dataset.label) button.dataset.label = label.textContent;
        label.textContent = "Retry";
        button.classList.add("failed");
        progress(button, null);
        if (line) {
            line.textContent = error.message;
            line.hidden = false;
        }
    }

    function clearFailures() {
        for (const button of document.querySelectorAll("button.failed")) {
            const label = button.querySelector(".label-text") || button;
            if (button.dataset.label) label.textContent = button.dataset.label;
            delete button.dataset.label;
            button.classList.remove("failed");
        }
        for (const line of document.querySelectorAll(".error-line")) {
            line.textContent = "";
            line.hidden = true;
        }
        // A Mac that doesn't answer still doesn't, whatever was tapped.
        if (offlineSince) showOffline();
    }

    // MARK: State

    let songs = [];
    let state = null;
    let stateAt = 0;
    /** The song view is open. */
    let open = false;
    let shift = 0;
    let relative = false;
    let speed = 1;
    let muted = new Set();
    /** Lock Key, Lock Tempo and Lock Instruments on the Mac: the next songs get the key, the tempo or the instruments. */
    let keeps = { keepKey: false, keepTempo: false, keepInstruments: false };
    const KEEPS = [["keep-key", "keepKey"], ["keep-tempo", "keepTempo"], ["keep-instruments", "keepInstruments"]];
    const keepsOf = (state) => ({ keepKey: Boolean(state?.keepKey), keepTempo: Boolean(state?.keepTempo), keepInstruments: Boolean(state?.keepInstruments) });
    let sheet = null;
    /** A change made here a moment ago, which the next answers about the Mac's state don't undo. */
    let touched = 0;
    let transportAt = 0;
    /** Play or pause tapped on the phone, which the page shows until the Mac reports the same, for at most 3 seconds. */
    let tapped = null;
    /** When play or pause was last tapped on the page. */
    let pageTapAt = -Infinity;

    const original = () => parseKey(state?.key);

    // MARK: Home

    /** Recents couldn't load the last time, and load again once the Mac answers. */
    let songsFailed = false;
    let songsAskedAt = -Infinity;

    async function loadSongs() {
        songsAskedAt = performance.now();
        try {
            songs = await api("/api/songs");
            songsFailed = false;
        } catch (error) {
            songsFailed = true;
            // The songs that were listed stay while the Mac is away.
            if (songs.length) return;
            return songsEmpty(error.message);
        }
        const list = $("songs");
        drawAnalyze();
        if (!songs.length) return songsEmpty("Play a song in Muskey to list it here");
        list.replaceChildren(...songs.map((item) => {
            const row = document.createElement("button");
            row.className = "row song-row";
            row.dataset.id = item.id;
            const texts = document.createElement("div");
            texts.className = "grow";
            const title = document.createElement("div");
            title.className = "song-title";
            title.textContent = item.title;
            const artist = document.createElement("div");
            artist.className = "song-artist";
            artist.textContent = item.artist || "";
            texts.append(title, artist);
            const pills = document.createElement("div");
            pills.className = "pills";
            drawSongKey(pills, item);
            const chevron = icon("chevron.right");
            chevron.classList.add("chevron");
            row.append(cover(item.cover ? `/api/cover/${item.id}` : null), texts, pills, chevron);
            row.onclick = () => playSong(item, row);
            return row;
        }));
    }

    // MARK: Analyze

    /** Analyze in the heading of Recent songs: the run that asks the Mac for keys one song at a time. */
    let analyzeRun = null;
    /** Songs that a run asked about, which aren't asked again while the page is open, even without a key. */
    const keysAsked = new Set();
    const keyMissing = (item) => !parseKey(item.key) && !keysAsked.has(item.id);

    /** The key pill of a recent song, a faint dot while it has none, or a spinner while Analyze reads it. */
    function drawSongKey(pills, item, fresh = false) {
        const key = parseKey(item.key);
        if (key) {
            pills.replaceChildren(pill(keyName(key), fresh ? "fresh" : ""));
            return;
        }
        if (keysAsked.has(item.id) && analyzeRun?.reading !== item.id) return pills.replaceChildren();
        const mark = document.createElement("span");
        mark.className = analyzeRun?.reading === item.id ? "key-reading" : "key-waiting";
        mark.setAttribute("role", "img");
        mark.setAttribute("aria-label", "Key not found yet");
        pills.replaceChildren(mark);
    }

    function redrawSongKey(item, fresh = false) {
        const pills = $("songs").querySelector(`[data-id="${CSS.escape(item.id)}"] .pills`);
        if (pills) drawSongKey(pills, item, fresh);
    }

    /** Analyze shows while a recent song has no key, and turns into "3 of 12" with a ✕ while it runs. */
    function drawAnalyze() {
        const button = $("songs-analyze");
        if (analyzeRun) {
            const fill = document.createElement("span");
            fill.className = "fill";
            fill.style.width = `${(analyzeRun.done / Math.max(analyzeRun.total, 1)) * 100}%`;
            const text = document.createElement("span");
            text.className = "text";
            text.textContent = `${analyzeRun.done} of ${analyzeRun.total}`;
            button.replaceChildren(fill, text, icon("xmark"));
            button.setAttribute("aria-label", "Stop analysis");
            button.hidden = false;
            return;
        }
        button.replaceChildren("Analyze");
        button.setAttribute("aria-label", "Analyze keys");
        button.hidden = !songs.some(keyMissing);
    }

    $("songs-analyze").onclick = () => {
        if (analyzeRun) {
            analyzeRun.stopped = true;
            const reading = songs.find((item) => item.id === analyzeRun.reading);
            analyzeRun = null;
            if (reading) redrawSongKey(reading);
            return drawAnalyze();
        }
        analyzeSongs();
    };

    /** Asks the Mac for the key of each recent song without one, one at a time; the Mac listens to a song it has no key for. */
    async function analyzeSongs() {
        const run = { total: songs.filter(keyMissing).length, done: 0, reading: null, stopped: false };
        analyzeRun = run;
        drawAnalyze();
        for (;;) {
            const item = songs.find(keyMissing);
            if (!item || run.stopped) break;
            // Recents can list more songs while the run goes on.
            run.total = run.done + songs.filter(keyMissing).length;
            run.reading = item.id;
            redrawSongKey(item);
            drawAnalyze();
            try {
                const found = await api("/api/key", { song: item.id }, 60000);
                item.key = found.key ?? item.key;
                item.bpm = item.bpm ?? found.bpm;
            } catch (error) {
                // A Mac that went away ends the run; a song that is no longer there is left without a key.
                if (error.message === UNREACHABLE) break;
            }
            keysAsked.add(item.id);
            if (run.stopped) return redrawSongKey(item, true);
            run.reading = null;
            run.done += 1;
            redrawSongKey(item, true);
            drawAnalyze();
        }
        if (analyzeRun === run) analyzeRun = null;
        drawAnalyze();
    }

    /** Recents without songs: a line that says why. */
    function songsEmpty(text) {
        const empty = document.createElement("div");
        empty.className = "empty";
        empty.textContent = text;
        $("songs").replaceChildren(empty);
    }

    /** The name of the Mac that answered last on this phone, for the pill while it doesn't answer. */
    const MAC_KEY = "muskey:mac";
    function rememberedMac() {
        try {
            return localStorage.getItem(MAC_KEY) || "Mac";
        } catch {
            return "Mac";
        }
    }
    function rememberMac(name) {
        try {
            if (name && localStorage.getItem(MAC_KEY) !== name) localStorage.setItem(MAC_KEY, name);
        } catch {}
    }

    /** The line in the song view while the Mac doesn't answer, which stays until the Mac answers again. */
    function showOffline() {
        $("song-error").textContent = UNREACHABLE;
        $("song-error").hidden = false;
    }

    /** A song of Recents plays on the Mac, and the song view opens on it once it plays. */
    async function playSong(item, row) {
        if (row.classList.contains("working")) return;
        preferPhone();
        clearFailures();
        const artist = row.querySelector(".song-artist");
        const asked = ++songAsked;
        try {
            await follow(await api("/api/play", { song: item.id }), row);
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message === "Stopped") return;
            progress(row, null);
            row.classList.add("failed");
            artist.dataset.artist = artist.textContent;
            artist.textContent = error.message;
            setTimeout(() => {
                row.classList.remove("failed");
                artist.textContent = artist.dataset.artist;
            }, 6000);
        }
    }

    /** When the Mac stopped answering: it sleeps, Muskey quit, or the network is gone. The song view then stops its
     * playhead and says so, and everything comes back with the next answer. */
    let offlineSince = 0;
    let missed = 0;
    /** The newest request for the state, and the newest one whose answer showed. An answer to a request older than
     * the one that showed is dropped, or it would move the playhead back. Answers that come later than the next request
     * still show, so that a network slower than the polls doesn't drop every answer. */
    let stateAsked = 0;
    let stateShown = 0;
    /** Requests for the state that haven't come back, so that the polls don't pile up on a slow network. */
    let stateWaiting = 0;

    async function refreshState() {
        const asked = performance.now();
        const mine = ++stateAsked;
        stateWaiting++;
        try {
            // The song view asks with view=song, which loads the stems model on the Mac for a tap on an instrument. The
            // Mac answers this at once, so 5 seconds without an answer already count as a miss.
            const next = await api(open ? "/api/state?view=song" : "/api/state", undefined, 5000).finally(() => stateWaiting--);
            if (mine < stateShown) return;
            stateShown = mine;
            // An answer to a request sent before the last play, pause or seek doesn't know about it yet.
            if (asked < transportAt && state && next.title === state.title) {
                next.playing = state.playing;
                next.position = macPosition();
            } else if (tapped && performance.now() < tapped.until && next.title === state?.title && next.playing !== tapped.playing) {
                // A player can take a second to pause or play, and macOS reports it half a second later still, so the
                // phone keeps what was tapped there until the Mac agrees or the time is up.
                next.playing = tapped.playing;
                next.position = macPosition();
            } else if (tapped && next.playing === tapped.playing) {
                tapped = null;
            }
            if (asked < bpmAt && state && next.title === state.title) next.bpm = state.bpm;
            state = next;
            if (output === "phone" && state.recordingDenied) {
                // The Mac can't hear its own sound, so the phone would play silence.
                player.stop();
                output = "mac";
                drawOutput();
                failIcon($("output-button"), new Error("Muskey isn't allowed to record the Mac's sound. Allow it on the Mac in System Settings > Privacy & Security > Screen & System Audio Recording"));
            }
            // A pause that the Mac never made, or a play from the Mac, brings the phone's sound back.
            if (state.playing) player.release();
            stateAt = performance.now();
            watchRewinds();
        } catch {
            if (mine < stateShown) return;
            // Two answers in a row have to be missing, since one can be lost on a weak network.
            if (++missed < 2 || offlineSince) return;
            offlineSince = performance.now();
            // The pill shows also when the Mac never answered since the page opened, with the name it had last time.
            $("mac").hidden = false;
            if (!state) $("mac-name").textContent = rememberedMac();
            $("mac").classList.add("offline");
            document.documentElement.classList.add("offline");
            showOffline();
            if (!songs.length) songsEmpty(UNREACHABLE);
            return;
        }
        missed = 0;
        if (offlineSince) {
            offlineSince = 0;
            document.documentElement.classList.remove("offline");
            $("song-error").hidden = true;
        }
        // Recents that couldn't load while the Mac was away load now, and again every 10 seconds while they fail.
        if (songsFailed && performance.now() - songsAskedAt > 10000) loadSongs();
        $("mac").hidden = false;
        $("mac").classList.remove("offline");
        $("mac-name").textContent = state.mac;
        rememberMac(state.mac);
        drawNow();
        drawNowPlaying();
        // A recording that starts on the Mac takes the song view's place, as it takes the HUD's.
        if (open && state.mic) openRecord();
        if (open) drawSong();
        drawRecord();
        if (state.mic && !recordPoll) pollRecord();
    }

    // MARK: Rewinds

    /** The Mac's output steps back in the song with a backspin once stems or lyrics are ready. The phone asks every
     * 200 ms while that is coming, since the usual 1.5 s would spin the record long after the scratch is heard. */
    let rewindsSeen = null;
    let askSoonUntil = 0;
    let askSoon = null;
    function watchRewinds() {
        if (state.rewindSoon) askSoonUntil = performance.now() + 2000;
        if (open && performance.now() < askSoonUntil && !askSoon) askSoon = setTimeout(() => { askSoon = null; refreshState(); }, 200);
        const rewinds = state.rewinds || 0;
        if (rewindsSeen != null && rewinds > rewindsSeen && open) {
            // The phone plays the Mac's sound a little later, so the record spins back when the scratch is heard here.
            const wait = (output === "phone" ? player.lag() : 0) - (state.rewindAgo || 0);
            if (wait > -1) setTimeout(spinBack, Math.max(0, wait * 1000));
        }
        rewindsSeen = rewinds;
    }

    /** Turns the disc back fast, slowing to a stop like the HUD's record, with "Rewinding" over the dimmed cover. */
    let discBack = 0;
    let rewindingTimer = null;
    function spinBack() {
        const record = $("cover-wrap");
        const disc = record.querySelector(".disc");
        record.classList.add("rewinding");
        clearTimeout(rewindingTimer);
        rewindingTimer = setTimeout(() => record.classList.remove("rewinding"), 1500);
        if (matchMedia("(prefers-reduced-motion: reduce)").matches || !disc.animate) return;
        // The turn back adds to the spin, so the disc carries on from the angle where the backspin left it.
        const from = discBack % 360;
        discBack = from - 468;
        disc.animate([{ rotate: `${from}deg` }, { rotate: `${discBack}deg` }], { duration: 900, easing: "cubic-bezier(0.12, 0.8, 0.3, 1)" });
        disc.style.rotate = `${discBack}deg`;
    }

    // MARK: Now Playing on the phone

    /** What the phone shows on its lock screen and in Control Center while it plays the Mac's sound: the song, its
     * cover and its position. The buttons there play, pause and move the song on the Mac. */
    let sessionSong = null;
    function drawNowPlaying() {
        const session = navigator.mediaSession;
        if (!session || typeof MediaMetadata !== "function" || !state) return;
        const song = `${state.title}\n${state.artist}\n${Boolean(state.cover)}`;
        if (song !== sessionSong) {
            sessionSong = song;
            // The cover of the song that plays now, whatever the query says: the query only makes a new song a new URL.
            const artwork = state.cover
                ? [{ src: new URL(`/api/nowcover?song=${encodeURIComponent(state.title || "")}`, location.href).href, sizes: "512x512", type: "image/jpeg" }]
                : [{ src: new URL("/icon-512.png", location.href).href, sizes: "512x512", type: "image/png" }];
            try {
                session.metadata = state.title ? new MediaMetadata({ title: state.title, artist: state.artist || "", artwork }) : null;
            } catch {
                // A browser that refuses the artwork shows the page's title instead.
            }
        }
        session.playbackState = !state.title ? "none" : state.playing ? "playing" : "paused";
        const duration = songDuration();
        const position = macPosition();
        if (!session.setPositionState || !(duration > 0) || position == null) return;
        try {
            const heard = position - (output === "phone" ? player.lag() : 0);
            session.setPositionState({ duration, position: Math.min(duration, Math.max(0, heard)), playbackRate: state.speed || 1 });
        } catch {
            // A position past the end, or a rate of 0, is refused, and the last one stays.
        }
    }

    /** Play or pause from this phone: the sound on the phone stops at once and the glyphs change at once, and the Mac
     * catches up. A player like Spotify can take a second to pause, and its last second would otherwise still play here. */
    function setPlaying(playing, fromPage = true) {
        if (!state) return;
        if (fromPage) pageTapAt = performance.now();
        if (playing) player.release();
        else player.hold();
        tapped = { playing, until: performance.now() + 3000 };
        state.position = macPosition();
        state.playing = playing;
        stateAt = performance.now();
        drawTransport();
        drawNowPlaying();
        return transport({ action: playing ? "play" : "pause" });
    }

    /** A button on the lock screen or in Control Center, sent to the Mac like the same button on the page. Chromium
     * sends Play or Pause by itself when the page's sound stops or starts, which would undo a tap on the page and then
     * play and pause in a loop, so those two are left out for a moment after a tap. */
    function sessionAction(action, seconds) {
        if (!state) return;
        if (action === "play" || action === "pause") {
            if (performance.now() - pageTapAt < 1500) return report(`media session: ${action} ignored after a tap on the page`, "debug");
            return setPlaying(action === "play", false);
        }
        // The lock screen's scrubber stays where it was dragged to, instead of going back until the Mac answers.
        if (seconds != null) {
            state.position = seconds;
            stateAt = performance.now();
        }
        drawNowPlaying();
        transport(seconds == null ? { action } : { action, seconds });
    }
    if (navigator.mediaSession) {
        const handlers = {
            play: () => sessionAction("play"),
            pause: () => sessionAction("pause"),
            seekbackward: () => sessionAction("back"),
            seekforward: () => sessionAction("forward"),
            seekto: (details) => details.seekTime != null && sessionAction("seek", Math.max(0, details.seekTime)),
        };
        for (const [name, handler] of Object.entries(handlers)) {
            try {
                navigator.mediaSession.setActionHandler(name, handler);
            } catch {
                // The browser doesn't offer this button.
            }
        }
    }

    /** The player, the key and the tempo that the Mac plays. The song view leaves out the two that its rows show. */
    function nowPills(target, full = true) {
        target.replaceChildren();
        if (state.app) target.append(pill(state.app));
        if (state.listening) target.append(pill("Listening", "listening"));
        if (!full) return;
        const key = parseKey(state.key);
        if (key) {
            const heardKey = heardOf(key, state.shift, state.relative);
            const content = document.createElement("span");
            content.style.display = "inline-flex";
            content.style.gap = "4px";
            content.append(keyName(heardKey));
            if (state.shift) {
                const badge = document.createElement("span");
                badge.className = "shift";
                badge.textContent = shown(state.shift);
                content.append(badge);
            }
            target.append(pill(content, state.shift || state.relative ? "honey" : ""));
        }
        if (state.bpm) target.append(pill(`${Math.round(state.bpm * state.speed)} BPM`, state.speed < 0.999 ? "slower" : state.speed > 1.001 ? "faster" : ""));
    }

    let nowCover;
    function drawNow() {
        if (state?.mic) {
            // A recording shows on the Now playing row, which opens it.
            $("now").disabled = false;
            $("now-chevron").hidden = false;
            setText($("now-title"), "Recording");
            setText($("now-artist"), state.mic.device || "");
            const pills = $("now-pills");
            const heard = state.mic.paused ? "Paused" : KIND_TITLES[state.mic.heard] ?? "Waiting";
            pills.replaceChildren(pill(`${recordClock(state.mic.seconds)} · ${heard}`, "recording"));
            const key = parseKey(state.mic.key);
            if (key) pills.append(pill(keyName(key)));
            if (nowCover !== "mic") {
                nowCover = "mic";
                $("now-cover").replaceChildren(cover(null));
            }
            return;
        }
        const playing = Boolean(state?.title);
        $("now").disabled = !playing;
        $("now-chevron").hidden = !playing;
        setText($("now-title"), playing ? state.title : "Nothing playing");
        setText($("now-artist"), playing ? state.artist || "" : "");
        if (playing) nowPills($("now-pills"));
        else $("now-pills").replaceChildren();
        const source = state?.cover ? `/api/nowcover?song=${encodeURIComponent(state.title || "")}` : null;
        if (source !== nowCover) {
            nowCover = source;
            $("now-cover").replaceChildren(cover(source));
        }
    }

    // MARK: Song view

    function show(view) {
        for (const name of ["home", "files", "song", "record"]) $(name).hidden = view !== name;
        scrollTo(0, 0);
        drawInstall();
    }

    let songCover;
    function openSong() {
        if (!state?.title) return;
        open = true;
        closeSheet();
        clearFailures();
        shift = state.shift;
        relative = state.relative;
        ringRelatives = ringRelative = relative;
        speed = state.speed;
        muted = new Set(state.mutedStems || []);
        volumes = { ...(state.stemVolumes || {}) };
        keeps = keepsOf(state);
        touched = 0;
        songCover = undefined;
        shared = null;
        pickedEnd = null;
        setDock(0, false);
        drawSong();
        drawAll();
        if ($("song").hidden) {
            leftAt = scrollY;
            offerGestures();
        }
        show("song");
        if (history.state?.song !== true) history.pushState({ song: true }, "");
        measureDock();
        startFrames();
    }

    /** How far the list that opened the song was scrolled. */
    let leftAt = 0;

    /** Back to the view that opened the song: the home view or the files of the Mac. */
    function closeSong() {
        open = false;
        closeSheet();
        setDock(0, false);
        // The list that opened the song is where it was left, not back at its top.
        const scroll = leftAt;
        leftAt = 0;
        if (history.state?.files === true) {
            show("files");
            return scrollTo(0, scroll);
        }
        show("home");
        scrollTo(0, scroll);
        loadSongs();
    }

    // The marks of the sites whose links Muskey opens, drawn here rather than fetched.
    const SOURCE_MARKS = {
        spotify: `<svg viewBox="0 0 26 26" aria-hidden="true"><rect width="26" height="26" fill="#1ed760"/><g fill="none" stroke="#000" stroke-linecap="round"><path d="M6.6 9.6c4.4-1.4 9.4-1 13 1.1" stroke-width="2.3"/><path d="M7.4 13.3c3.7-1.1 7.8-.7 10.8 1" stroke-width="1.9"/><path d="M8.2 16.7c3-.8 6.2-.5 8.5.9" stroke-width="1.6"/></g></svg>`,
        youtube: `<svg viewBox="0 0 26 26" aria-hidden="true"><rect width="26" height="26" fill="#ff0033"/><path d="M10.4 8.6v8.8l7.2-4.4z" fill="#fff"/></svg>`,
    };
    // The ring's colour for each source; another app's comes from its icon.
    const SOURCE_RINGS = { spotify: "#1ed760", youtube: "#ff0033", file: "rgb(228 88 96)", link: "rgb(228 88 96)" };

    /** The badge on the cover and the colour of its ring, drawn again only when the source changes. */
    function drawSource() {
        const wrap = $("cover-wrap");
        const badge = $("source-badge");
        wrap.classList.toggle("listening", Boolean(state.listening));
        const kind = state.source || "";
        const key = kind === "app" ? `app:${state.sourceApp}` : kind;
        if (badge.dataset.key === key) return;
        badge.dataset.key = key;
        badge.replaceChildren();
        wrap.style.setProperty("--ring", SOURCE_RINGS[kind] || "rgb(228 88 96)");
        if (SOURCE_MARKS[kind]) {
            badge.innerHTML = SOURCE_MARKS[kind];
        } else if (kind === "app" && state.sourceApp) {
            const image = document.createElement("img");
            image.alt = "";
            image.onload = () => {
                const color = iconColor(image);
                if (color && badge.dataset.key === key) wrap.style.setProperty("--ring", color);
            };
            image.onerror = () => {
                badge.hidden = true;
            };
            image.src = `/api/appicon/${encodeURIComponent(state.sourceApp)}`;
            badge.append(image);
        }
        badge.hidden = !badge.firstChild;
    }

    /** The most colourful tone of an app's icon, for its ring: each pixel counts by how saturated it is. */
    function iconColor(image) {
        try {
            const canvas = document.createElement("canvas");
            canvas.width = canvas.height = 24;
            const context = canvas.getContext("2d", { willReadFrequently: true });
            context.drawImage(image, 0, 0, 24, 24);
            const pixels = context.getImageData(0, 0, 24, 24).data;
            let r = 0, g = 0, b = 0, total = 0;
            for (let i = 0; i < pixels.length; i += 4) {
                if (pixels[i + 3] < 200) continue;
                const max = Math.max(pixels[i], pixels[i + 1], pixels[i + 2]), min = Math.min(pixels[i], pixels[i + 1], pixels[i + 2]);
                const weight = max ? ((max - min) / max) ** 2 : 0;
                r += pixels[i] * weight;
                g += pixels[i + 1] * weight;
                b += pixels[i + 2] * weight;
                total += weight;
            }
            return total > 1 ? `rgb(${Math.round(r / total)} ${Math.round(g / total)} ${Math.round(b / total)})` : null;
        } catch {
            return null;
        }
    }

    function drawSong() {
        drawRecordingSong();
        const song = `${state.title}\n${state.artist}`;
        if (song !== zoomSong) {
            zoomSong = song;
            zoom = 1;
            zoomAnimation = null;
            autoZoomed = false;
        }
        // The Song title setting picks one of these places, and the others stay hidden.
        const title = state.title || "Nothing playing", artist = state.artist || "";
        for (const id of ["song-title", "bar-title", "disc-title", "groove-title"]) setText($(id), title);
        for (const id of ["song-artist", "bar-artist", "disc-artist", "groove-artist"]) setText($(id), artist);
        // The song that a skip asked for came, and the record and the title come in with it.
        if (flight?.sent && song !== flight.song) land(flight);
        drawSource();
        const source = state.cover ? `/api/nowcover?song=${encodeURIComponent(state.title || "")}` : null;
        if (source !== songCover) {
            songCover = source;
            drawCover(source);
        }
        drawTranscribePill();
        if ((state.separating ?? null) !== drawnSeparating) drawStems();
        if ((state.bpm ?? null) !== drawnBPM) drawSpeed();
        drawSaveAndNotes();
        drawTransport();
        drawOutput();
        // The Mac's state wins, unless a change was just made here and the Mac hasn't applied it yet.
        if (Date.now() - touched > 3000) {
            const stems = new Set(state.mutedStems || []);
            const levels = state.stemVolumes || {};
            const sameLevels = STEMS.every((s) => Math.abs((levels[s.name] ?? 1) - volumeOf(s.name)) < 0.001);
            const kept = keepsOf(state);
            const changed = shift !== state.shift || relative !== state.relative || Math.abs(speed - state.speed) > 0.001
                || stems.size !== muted.size || [...stems].some((name) => !muted.has(name)) || drawnKey !== (state.key ?? null) || !sameLevels
                || Object.keys(kept).some((name) => kept[name] !== keeps[name]);
            shift = state.shift;
            relative = state.relative;
            speed = state.speed;
            muted = stems;
            volumes = { ...levels };
            keeps = kept;
            if (changed) drawAll();
        }
    }

    /** The cover as the record's label, as the whole disc for the On cover title, and as the colours of the glow. */
    function drawCover(source) {
        $("song-cover").replaceChildren(cover(source, true));
        const record = $("cover-wrap");
        record.style.setProperty("--cover", source ? `url("${source}")` : "none");
        record.classList.toggle("no-cover", !source);
        const glow = $("glow");
        glow.classList.remove("on");
        if (!source) return;
        const image = new Image();
        image.onload = () => {
            const colors = coverColors(image);
            if (songCover !== source || !colors) return;
            glow.style.setProperty("--c1", colors[0]);
            glow.style.setProperty("--c2", colors[1]);
            glow.classList.add("on");
        };
        image.src = source;
    }

    /** The cover's most colourful tone and its average tone, for the glow behind the record. */
    function coverColors(image) {
        try {
            const canvas = document.createElement("canvas");
            canvas.width = canvas.height = 16;
            const context = canvas.getContext("2d", { willReadFrequently: true });
            context.drawImage(image, 0, 0, 16, 16);
            const pixels = context.getImageData(0, 0, 16, 16).data;
            const vivid = [0, 0, 0, 0], plain = [0, 0, 0, 0];
            for (let i = 0; i < pixels.length; i += 4) {
                const [r, g, b] = [pixels[i], pixels[i + 1], pixels[i + 2]];
                const max = Math.max(r, g, b), min = Math.min(r, g, b);
                const weight = max ? ((max - min) / max) ** 2 * (max / 255) : 0;
                vivid[0] += r * weight;
                vivid[1] += g * weight;
                vivid[2] += b * weight;
                vivid[3] += weight;
                plain[0] += r;
                plain[1] += g;
                plain[2] += b;
                plain[3] += 1;
            }
            const css = ([r, g, b, total]) => `rgb(${Math.round(r / total)} ${Math.round(g / total)} ${Math.round(b / total)})`;
            const average = css(plain);
            return [vivid[3] > 2 ? css(vivid) : average, average];
        } catch {
            return null;
        }
    }

    function drawAll() {
        drawKeys();
        drawSpeed();
        drawStems();
        drawKeeps();
        drawSaveAndNotes();
    }

    /** The locks: Lock key beside the key while the key is changed or the lock is on, so it can be turned off in the
     *  song's key, and Lock tempo and Lock instruments at the end of the Tempo and Instruments heads. */
    function drawKeeps() {
        for (const [id, name] of KEEPS) $(id).setAttribute("aria-pressed", String(keeps[name]));
        $("keep-key").hidden = !(state?.key && (shift !== 0 || relative)) && !keeps.keepKey;
    }

    // MARK: Key

    /** The song's key that the ring shows, which a new song or a listen changes. */
    let drawnKey = null;
    const SVG = "http://www.w3.org/2000/svg";

    function svgElement(name, attributes = {}) {
        const element = document.createElementNS(SVG, name);
        for (const [attribute, value] of Object.entries(attributes)) element.setAttribute(attribute, value);
        return element;
    }

    /** A key's name for the ring, with its sharp or flat faded and a small m for minor, as the HUD writes it. */
    function ringName(face, key) {
        const name = document.createElement("span");
        face.append(name);
        for (const character of tonic(key)) {
            const part = document.createElement("span");
            if ("♯♭".includes(character)) part.className = "acc";
            part.textContent = character;
            name.append(part);
        }
        if (key.minor) {
            const m = document.createElement("span");
            m.className = "m";
            m.textContent = "m";
            name.append(m);
        }
    }

    /**
     * The ring shows the relatives instead of the song's mode, after a flick on it or once a relative key is picked.
     * A tap picks a key in the mode that the ring shows.
     */
    let ringRelatives = false;
    let ringRelative = false;

    /**
     * A key's slice of the ring as its card draws it, around the middle of the band at 132 with up pointing outwards:
     * a twelfth of the ring between the radii 113 and 151.
     */
    const CARD_SLICE = cardSlice(1, 1);

    /** A key's slice as a card draws it, `width` of a twelfth of the ring wide and `thickness` of the band, which is
     * narrower and thinner while the ring opens for the record (`openRing`). */
    function cardSlice(width, thickness) {
        const half = (Math.PI / 12) * width, middle = 132;
        const outer = (middle + 19 * thickness).toFixed(2), inner = (middle - 19 * thickness).toFixed(2);
        const at = (radius, angle) => `${(radius * Math.sin(angle)).toFixed(2)} ${(middle - radius * Math.cos(angle)).toFixed(2)}`;
        return `M${at(outer, -half)}A${outer} ${outer} 0 0 1 ${at(outer, half)}L${at(inner, half)}A${inner} ${inner} 0 0 0 ${at(inner, -half)}Z`;
    }

    /** SwiftUI's spring(duration: 0.42, bounce: 0.28), which the HUD's keys flip with, as a CSS easing. */
    const FLIP_SPRING = (() => {
        const damping = 0.72, omega = (2 * Math.PI) / 0.42, damped = omega * Math.sqrt(1 - damping * damping), length = 0.75;
        const points = [];
        for (let i = 0; i <= 60; i++) {
            const t = (length * i) / 60;
            const x = 1 - Math.exp(-damping * omega * t) * (Math.cos(damped * t) + ((damping * omega) / damped) * Math.sin(damped * t));
            points.push(x.toFixed(4));
        }
        const easing = CSS.supports?.("transition-timing-function", "linear(0, 1)") ? `linear(${points.join(", ")})` : "cubic-bezier(0.3, 1.35, 0.6, 1)";
        return { duration: length * 1000, easing };
    })();
    /** The keys flip one after another, clockwise from the top, like on the HUD. */
    const FLIP_STAGGER = 22;

    /**
     * The circle of fifths, as the HUD's ring draws it: the song's key at the top with a dot, and a fifth up for each
     * step clockwise. The selected key is filled, keys a fourth or a fifth from it are red, keys a whole step from it
     * are sage, and the relative of the selected key is outlined. A song without a key shows the shifts in semitones.
     *
     * `flip` is true after a flick: every key turns over to the other mode, one after another clockwise from the top.
     */
    function drawKeys(flip = false) {
        drawnKey = state?.key ?? null;
        const key = original();
        if (relative !== ringRelative) ringRelatives = ringRelative = relative;
        if (!key) ringRelatives = false;
        const ring = $("fifths");
        const labels = $("ring-labels");
        ring.replaceChildren();
        labels.replaceChildren();
        const c = 153, r = 132, band = 19;
        const point = (radius, angle) => [c + Math.sin(angle) * radius, c - Math.cos(angle) * radius];
        const at = (radius, angle) => point(radius, angle).map((n) => n.toFixed(2)).join(" ");
        const slice = (mid, from, to) => {
            const half = Math.PI / 12;
            return `M${at(to, mid - half)}A${to} ${to} 0 0 1 ${at(to, mid + half)}L${at(from, mid + half)}A${from} ${from} 0 0 0 ${at(from, mid - half)}Z`;
        };
        const selected = fold(shift);
        /** The classes of a key at an offset, in the mode that the ring shows or in the other one. */
        const look = (offset, second) => {
            const inColumn = offset === selected;
            const classes = [];
            if (offset === 0 && !second) classes.push("orig");
            if (key ? inColumn && relative === second : inColumn) classes.push("sel");
            else if (inColumn) classes.push("partner");
            else {
                const steps = harmony(offset - shift);
                if (steps === 1) classes.push("h1");
                else if (steps === 2) classes.push("h2");
            }
            return classes;
        };
        const face = (offset, second, side) => {
            const element = document.createElement("span");
            element.className = ["face", side, ...look(offset, second)].join(" ");
            const shape = svgElement("svg", { class: "slice", viewBox: "-41 -24 82 48", "aria-hidden": "true" });
            shape.append(svgElement("path", { d: CARD_SLICE }));
            element.append(shape);
            const text = document.createElement("span");
            text.className = "text";
            element.append(text);
            if (key) {
                const transposed = transpose(key, offset);
                ringName(text, second ? relativeOf(transposed) : transposed);
            } else text.textContent = shown(offset);
            if (key && offset === 0 && !second) text.append(Object.assign(document.createElement("i"), { className: "odot" }));
            return element;
        };
        const shownSide = ringRelatives;
        const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;
        // One unit of the ring's 306 wide drawing, in pixels, for the push outwards while a key flips.
        const unit = (labels.offsetWidth || 306) / 306;
        for (let step = 0; step < 12; step++) {
            const angle = (step * Math.PI) / 6;
            const offset = fold(step * 7);
            const inColumn = offset === selected;
            // The slices of the SVG only catch the taps and the flicks; the keys that show are drawn over them.
            const slot = svgElement("g", { class: "rk", role: "button" });
            slot.append(svgElement("path", { d: slice(angle, r - band, r + band) }));
            if (key) {
                const transposed = transpose(key, offset);
                const name = shownSide ? relativeOf(transposed) : transposed;
                slot.setAttribute("aria-label", `${tonic(name)} ${name.minor ? "minor" : "major"}`);
            } else slot.setAttribute("aria-label", `${shown(offset)} semitones`);
            slot.setAttribute("aria-pressed", String(look(offset, shownSide).includes("sel")));
            slot.dataset.offset = String(inColumn ? shift : offset);
            slot.dataset.step = String(step);
            ring.append(slot);

            // Each key is a card in HTML, turned to face outwards, since Safari draws SVG flat when it turns in 3D.
            const [x, y] = point(r, angle);
            const card = document.createElement("span");
            card.className = "rs";
            card.style.left = `${((x / 306) * 100).toFixed(3)}%`;
            card.style.top = `${((y / 306) * 100).toFixed(3)}%`;
            const turn = `${step * 30}deg`;
            card.style.setProperty("--turn", turn);
            card.append(face(offset, shownSide, "face-front"));
            if (key) card.append(face(offset, !shownSide, "face-back"));
            labels.append(card);
            if (!flip) continue;
            const delay = step * FLIP_STAGGER;
            if (reduceMotion) {
                card.animate([{ opacity: 0 }, { opacity: 1 }], { duration: 200, delay, easing: "ease-out", fill: "backwards" });
                continue;
            }
            // The card turns over on the line that touches the ring at its place, with its side nearest to the eye
            // swinging outwards, as if pushed from the middle of the disc, and lifts out a little on the way.
            const depth = `${(unit * 150).toFixed(0)}px`;
            const lift = `${(-7 * unit).toFixed(1)}px`;
            const place = `translate(-50%, -50%) rotate(${turn})`;
            card.style.zIndex = "1";
            card.animate(
                [
                    { transform: `${place} translateY(0px) perspective(${depth}) rotateX(-180deg)` },
                    { transform: `${place} translateY(${lift}) perspective(${depth}) rotateX(-90deg)`, offset: 0.5 },
                    { transform: `${place} translateY(0px) perspective(${depth}) rotateX(0deg)` },
                ],
                { duration: FLIP_SPRING.duration, easing: FLIP_SPRING.easing, delay, fill: "backwards" },
            ).finished.then(() => card.style.removeProperty("z-index"), () => {});
        }
        // The key that plays once it changed, after the song's key. The row stays empty while the song plays in its key.
        const change = $("change-pill");
        change.hidden = !key || (shift === 0 && !relative);
        $("key-reset").hidden = shift === 0 && !relative;
        drawKeeps();
        change.classList.toggle("honey", Boolean(key) && (shift !== 0 || relative));
        if (key && shift === 0 && !relative) change.replaceChildren(keyName(key));
        else if (key) {
            const content = document.createElement("span");
            content.style.display = "inline-flex";
            content.style.gap = "4px";
            content.style.alignItems = "baseline";
            content.append(keyName(key), " → ", keyName(heardOf(key, shift, relative)));
            if (shift) {
                const badge = document.createElement("span");
                badge.className = "shift";
                badge.textContent = shown(shift);
                content.append(badge);
            }
            change.replaceChildren(content);
        }
    }

    /**
     * A tap on a key picks it. A flick up or down on any key turns every name over to the other mode, which the next
     * tap then picks from. On a song without a key, the ring has no other mode and a flick does nothing.
     */
    function ringGestures() {
        const ring = $("fifths");
        let start = null;
        let flicked = 0;
        let pressed = null;
        const release = () => {
            pressed?.classList.remove("down");
            pressed = null;
        };
        ring.addEventListener("pointerdown", (event) => {
            const slot = event.target.closest(".rk");
            if (!event.isPrimary || !slot) return;
            start = { x: event.clientX, y: event.clientY, id: event.pointerId };
            pressed = $("ring-labels").children[Number(slot.dataset.step)];
            pressed?.classList.add("down");
        });
        ring.addEventListener("pointermove", (event) => {
            if (!start || event.pointerId !== start.id) return;
            const dx = event.clientX - start.x, dy = event.clientY - start.y;
            if (Math.abs(dy) < 18 || Math.abs(dy) < Math.abs(dx) * 1.4) return;
            start = null;
            flicked = Date.now();
            release();
            if (!original()) return;
            ringRelatives = !ringRelatives;
            drawKeys(true);
        });
        const end = (event) => {
            if (start && event.pointerId === start.id) start = null;
            release();
        };
        ring.addEventListener("pointerup", end);
        ring.addEventListener("pointercancel", end);
        ring.addEventListener("click", (event) => {
            const slot = event.target.closest(".rk");
            if (!slot || Date.now() - flicked < 500) return;
            setKey(Number(slot.dataset.offset), ringRelatives);
        });
    }

    function setKey(newShift, newRelative) {
        const previousRelative = relative;
        shift = Math.max(-12, Math.min(12, newShift));
        relative = Boolean(newRelative);
        clearFailures();
        drawKeys();
        if (sheet && (sheet.state.shift !== shift || sheet.state.relative !== relative)) sheet.set({ shift, relative });
        const key = original();
        // A number keeps the mode on the Mac, and a key's name moves to its mode.
        live({ key: key && relative !== previousRelative ? ascii(heardOf(key, shift, relative)) : signed(shift) });
    }

    // MARK: Tempo

    /** Muskey Player plays a song faster too, and another player's song can only be slowed down. */
    const fastest = () => (state?.app === "Muskey Player" ? 1.5 : 1);
    /** A speed as a multiple of the song's tempo: 0.9x, 1x, 1.25x. */
    const times = (value) => `${Number(value.toFixed(2))}x`;

    /** The song's tempo that the stepper shows. */
    let drawnBPM = null;

    /** The tempo in BPM inside the stepper, or the speed when the song's BPM isn't known, and the speed above it. */
    function drawSpeed() {
        const bpm = state?.bpm;
        drawnBPM = bpm ?? null;
        const tone = speed < 0.999 ? "slower" : speed > 1.001 ? "faster" : "";
        $("speed-reset").hidden = Math.abs(speed - 1) < 0.001;
        const speedPill = $("speed-pill");
        speedPill.hidden = !bpm;
        speedPill.textContent = times(speed);
        speedPill.className = `pill ${tone}`;
        $("bpm-value").textContent = bpm ? String(Math.round(bpm * speed)) : times(speed);
        $("bpm-unit").hidden = !bpm;
        const value = $("speed-value");
        value.dataset.tone = tone;
        value.setAttribute("aria-valuetext", bpm ? `${Math.round(bpm * speed)} BPM, ${times(speed)}` : times(speed));
        for (const button of $("wide-step").querySelectorAll("button[data-step]")) {
            button.disabled = Number(button.dataset.step) < 0 ? speed <= 0.5 + 0.001 : speed >= fastest() - 0.001;
        }
    }

    /** When the BPM was last doubled or halved here: an answer about the Mac's state asked before that doesn't know. */
    let bpmAt = 0;

    /** Doubles or halves the tempo shown for the song (160 → 320 or 80). The Mac keeps it for the song, so the HUD and the
     * phone show the same number from then on. */
    async function scaleBPM(up) {
        const bpm = state?.bpm;
        if (!bpm) return;
        const next = bpm * (up ? 2 : 0.5);
        const number = $("bpm-value");
        if (next < 20 || next > 500) {
            number.animate?.([{ translate: "0 0" }, { translate: `0 ${up ? -4 : 4}px` }, { translate: "0 0" }], { duration: 220, easing: "ease-out" });
            return;
        }
        bpmAt = performance.now();
        state.bpm = next;
        drawSpeed();
        drawNow();
        number.animate?.([{ translate: `0 ${up ? 14 : -14}px`, opacity: 0 }, { translate: "0 0", opacity: 1 }], { duration: 250, easing: "cubic-bezier(0.2, 0.9, 0.3, 1)" });
        navigator.vibrate?.(10);
        try {
            const answer = await api("/api/bpm", { scale: up ? "up" : "down" });
            bpmAt = performance.now();
            if (state && answer?.bpm) state.bpm = answer.bpm;
        } catch (error) {
            if (state) state.bpm = bpm;
            $("song-error").textContent = error.message;
            $("song-error").hidden = false;
            setTimeout(() => { if (!offlineSince) $("song-error").hidden = true; }, 6000);
        }
        drawSpeed();
        drawNow();
    }

    function setSpeed(value) {
        const next = Math.round(Math.max(0.5, Math.min(fastest(), value)) * 100) / 100;
        if (Math.abs(next - speed) < 0.001) return;
        speed = next;
        clearFailures();
        drawSpeed();
        live({ speed });
    }

    /**
     * A tap on the label in the middle plays or pauses as soon as the finger lifts, like a click on the HUD's record,
     * and a second tap there starts the song over calmly. The groove around it is for double taps, which act as soon
     * as the second tap presses: its left side plays the previous song and its right side the next one, each with its
     * glyph, and its top and bottom start the song over calmly. A single tap on the groove plays or pauses once no
     * second tap came, so a double tap there never plays or pauses on the way. While paused, the cover is dimmed
     * and a little blurred under a white play glyph, and a finger on the record dims and blurs it more, as the pointer
     * over the HUD's cover does.
     */
    function recordButton() {
        const record = $("cover-wrap");
        // The last tap and its zone, which a press soon after completes into a double tap, with whether the song played
        // before that tap. `skipped` is set once a double tap acted, so that more quick taps on the same side skip again.
        let last = null;
        // The finger that is down acted at its press, so its lift does nothing more.
        let tookPress = false;
        // A tap on the groove, which plays or pauses once the time for a second tap has passed.
        let waitingTap = null;
        const zone = (event) => {
            const box = record.getBoundingClientRect();
            const dx = event.clientX - (box.left + box.width / 2), dy = event.clientY - (box.top + box.height / 2);
            // The label in the middle, or the middle of the cover when the cover fills the disc (On cover).
            const cover = document.documentElement.dataset.songTitle === "cover" && !record.classList.contains("no-cover");
            const middle = cover ? 0.5 : parseFloat(getComputedStyle(record).getPropertyValue("--label")) || 0.54;
            if (Math.hypot(dx, dy) <= (box.width / 2) * middle) return "middle";
            if (Math.abs(dy) > Math.abs(dx)) return dy < 0 ? "top" : "bottom";
            return dx < 0 ? "left" : "right";
        };
        const ends = (where) => where === "top" || where === "bottom";
        const pressed = (event) => {
            const now = performance.now();
            if (!last || now - last.at > SECOND_TAP) {
                last = null;
                return false;
            }
            let where = zone(event);
            // The top and the bottom of the groove do the same, so a pair split between them still counts.
            if (ends(where) && ends(last.zone)) where = last.zone;
            // The label and the top and bottom start the song over once; only the sides skip again on more taps.
            if (where !== last.zone || (last.skipped && where !== "left" && where !== "right")) {
                last = null;
                return false;
            }
            clearTimeout(waitingTap);
            waitingTap = null;
            recordSecondTap(where, last.skipped ? null : last.played);
            last = { ...last, at: now, skipped: true };
            return true;
        };
        const up = () => record.classList.remove("hot");
        record.addEventListener("pointerdown", (event) => {
            if (!event.isPrimary || event.button > 0) return;
            tookPress = pressed(event);
            // A second tap that acted doesn't dim the record under the play or pause glyph.
            if (!tookPress) record.classList.add("hot");
        });
        record.addEventListener("pointerup", up);
        record.addEventListener("pointercancel", up);
        record.addEventListener("pointerleave", up);
        // A slide sideways skips, and the click that a mouse makes at its end doesn't play or pause.
        let slid = false;
        record.addEventListener("pointerdown", () => { slid = false; });
        slideSideways(record, () => {
            slid = true;
            up();
            clearTimeout(waitingTap);
            waitingTap = null;
            last = null;
        });
        // A long press loops the whole song, or stops that loop, as it turns Repeat song on or off on the iPhone.
        let hold = null;
        let heldLong = false;
        const letGo = () => {
            clearTimeout(hold?.timer);
            hold = null;
        };
        record.addEventListener("pointerdown", (event) => {
            letGo();
            heldLong = false;
            if (!event.isPrimary || event.button > 0 || tookPress) return;
            hold = { x: event.clientX, y: event.clientY };
            hold.timer = setTimeout(() => {
                hold = null;
                if (slid) return;
                heldLong = true;
                up();
                clearTimeout(waitingTap);
                waitingTap = null;
                last = null;
                navigator.vibrate?.(10);
                toggleRepeat();
            }, 500);
        });
        record.addEventListener("pointermove", (event) => {
            if (hold && Math.hypot(event.clientX - hold.x, event.clientY - hold.y) > 10) letGo();
        });
        for (const name of ["pointerup", "pointercancel", "pointerleave"]) record.addEventListener(name, letGo);
        record.addEventListener("contextmenu", (event) => event.preventDefault());
        record.addEventListener("click", (event) => {
            if (heldLong) {
                heldLong = false;
                return;
            }
            if (tookPress) {
                tookPress = false;
                return;
            }
            if (slid) {
                slid = false;
                return;
            }
            const where = zone(event);
            last = { at: performance.now(), zone: where, played: Boolean(state?.playing), skipped: false };
            if (where === "middle") return $("mac-play").click();
            if (waitingTap) {
                clearTimeout(waitingTap);
                $("mac-play").click();
            }
            waitingTap = setTimeout(() => {
                waitingTap = null;
                $("mac-play").click();
            }, SECOND_TAP);
        });
        record.addEventListener("keydown", (event) => {
            if (event.key !== "Enter" && event.key !== " ") return;
            event.preventDefault();
            $("mac-play").click();
        });
    }

    /** How long after a tap on the record a press still counts as its second tap, in milliseconds. */
    const SECOND_TAP = 350;

    /**
     * The second tap of a pair on the record, at its press. `played` says whether the song played before the first
     * tap; a first tap on the label played or paused it, and starting over takes that back. Null for each quick tap
     * after the pair on the same side, which skips again. A first tap on the groove did nothing yet. Next on the last
     * song of Muskey Player's list does nothing, and Previous only starts the song over a few seconds into it or on
     * the first song.
     */
    async function recordSecondTap(zone, played) {
        if (!state?.title) return;
        if (zone === "middle") return startOverCalmly(played != null ? played : Boolean(state.playing));
        if (zone === "top" || zone === "bottom") return startOverCalmly(Boolean(state.playing));
        const forward = zone === "right";
        if (forward && state.hasNext === false) return;
        skipGlyph(forward);
        navigator.vibrate?.(10);
        skipSong(forward);
    }

    /** The previous or next glyph on its side of the record, at full strength the moment the tap presses, then fading. */
    function skipGlyph(forward) {
        const glyph = $("skip-glyph");
        glyph.classList.toggle("forward", forward);
        glyph.querySelector(".icon").style.setProperty("--symbol", symbol(forward ? "forward.fill" : "backward.fill"));
        glyph.getAnimations().forEach((animation) => animation.cancel());
        if (!glyph.animate) return;
        glyph.animate([
            { opacity: 1, scale: 1, offset: 0 },
            { opacity: 1, scale: 1, offset: 0.43 },
            { opacity: 0, scale: 1.12, offset: 1 },
        ], { duration: 700, easing: "ease-out" });
    }

    // MARK: Skips

    /**
     * Makes the record, the title and the ring follow a finger that slides `element` sideways, as the iPhone app does
     * (see `slideTo`). When the finger lifts past a third of the way to the edge, or flicks fast the way of the skip, it
     * plays the next song towards the left and the previous one towards the right. A finger on its way back towards the
     * middle cancels the skip, and everything springs back. A slide that starts up or down is left to the page.
     * `started` is told when a slide starts, so that the record can take back the tap that its press began.
     */
    function slideSideways(element, started) {
        let finger = null;
        element.addEventListener("pointerdown", (event) => {
            if (!event.isPrimary || event.button > 0) return;
            finger = { id: event.pointerId, x: event.clientX, y: event.clientY, dx: 0, sliding: false, moves: [] };
        });
        // A mouse would drag the cover's image away instead, and the slide would get no more moves.
        element.addEventListener("dragstart", (event) => event.preventDefault());
        element.addEventListener("pointermove", (event) => {
            if (!finger || event.pointerId !== finger.id) return;
            const dx = event.clientX - finger.x, dy = event.clientY - finger.y;
            if (!finger.sliding) {
                if (Math.hypot(dx, dy) < 10) return;
                if (Math.abs(dy) >= Math.abs(dx)) {
                    finger = null;
                    return;
                }
                finger.sliding = true;
                element.setPointerCapture?.(event.pointerId);
                // A record or a title that is still coming in stops where it is and follows the finger from there.
                for (const part of flyingParts()) {
                    flying.get(part.element)?.cancel();
                    flying.delete(part.element);
                }
                slideReturn?.cancel();
                started?.();
            }
            finger.moves.push({ x: event.clientX, at: event.timeStamp });
            if (finger.moves.length > 12) finger.moves.shift();
            // On the last song there is no next one, so the slide gives only a little towards the left.
            finger.dx = dx < 0 && state?.hasNext === false ? dx * 0.25 : dx;
            slideTo(finger.dx);
            // A short buzz marks the point past which the slide skips, both ways.
            const armed = slideFade(finger.dx) > SKIP_FADE && (finger.dx > 0 || state?.hasNext !== false);
            if (armed !== finger.armed) {
                finger.armed = armed;
                navigator.vibrate?.(8);
            }
        });
        const lift = (event, cancelled) => {
            if (!finger || event.pointerId !== finger.id) return;
            const { sliding, moves, dx, armed } = finger;
            finger = null;
            if (!sliding) return;
            // The speed over the last tenth of a second, which is 0 when the finger rested before it lifted.
            const recent = moves.filter((move) => event.timeStamp - move.at < 100);
            const span = recent.length ? event.timeStamp - recent[0].at : 0;
            const speed = span > 0 ? ((event.clientX - recent[0].x) / span) * 1000 : 0;
            const forward = dx < 0;
            const towards = forward ? -speed : speed;
            const skips = Math.abs(dx) > 8 && ((slideFade(dx) > SKIP_FADE && towards > -300) || towards > 600);
            if (cancelled || !state?.title || !skips || (forward && state.hasNext === false)) return slideBack(dx);
            // A flick that skips before the buzz gets its buzz now.
            if (!armed) navigator.vibrate?.(10);
            // Only a finger still moving the way of the skip carries its speed into the flight.
            skipSong(forward, Math.max(0, towards));
        };
        element.addEventListener("pointerup", (event) => lift(event, false));
        element.addEventListener("pointercancel", (event) => lift(event, true));
    }

    /** How far a slide of `x` pixels took the record and the title towards the edge of the screen, from 0 in the middle
     * to 1 at the edge, where they are gone. */
    const slideFade = (x) => Math.min(1, Math.abs(x) / Math.max(1, innerWidth / 2));
    /** A slide past this part of the way to the edge skips when the finger lifts. */
    const SKIP_FADE = 0.3;
    /** The animation that brings the record, the title and the ring back after a slide that didn't skip. */
    let slideReturn = null;

    /** The record and the title as a slide of `x` pixels leaves them. They move with the finger, and they blur, stretch
     * and fade the closer they get to the edge. The blur builds up late, so they stay sharp near the middle. The ring
     * opens for the record wherever the record is (`followRecord`). */
    function slideFrames(x) {
        const p = slideFade(x);
        const smear = 0.8 * p * p;
        const parts = flyingParts().map((part) => ({
            element: part.element,
            frame: { translate: `${x}px 0`, scale: `${1 + part.stretch * smear} 1`, filter: `blur(${part.blur * smear}px)`, opacity: 1 - p * p },
        }));
        return { parts };
    }

    /** Draws the record and the title where the finger slid them, with inline styles that a skip or the way back
     * clears. */
    function slideTo(x) {
        const { parts } = slideFrames(x);
        for (const { element, frame } of parts) Object.assign(element.style, frame);
        followRecord();
    }

    /** Takes away the inline styles that a slide left on the record and the title. */
    function clearSlide() {
        for (const part of flyingParts()) {
            for (const name of ["translate", "scale", "filter", "opacity"]) part.element.style.removeProperty(name);
        }
    }

    /** A slide that didn't skip: the record, the title and the ring go back to their places together, without a
     * bounce, through the same poses as on the way out. */
    function slideBack(from) {
        clearSlide();
        if (!from) return;
        const steps = 12;
        const poses = [];
        for (let i = 0; i <= steps; i++) {
            const u = i / steps;
            // A critically damped spring, which ends close enough to the middle at this length.
            const k = 6 * u;
            poses.push(slideFrames(i === steps ? 0 : from * (1 + k) * Math.exp(-k)));
        }
        const animations = poses[0].parts.map((part, index) =>
            part.element.animate(poses.map((pose) => pose.parts[index].frame), { duration: 350 }));
        animations.forEach((animation, index) => fly(poses[0].parts[index].element, animation));
        slideReturn = { cancel: () => animations.forEach((animation) => animation.cancel()) };
        followRecord();
    }

    /** A slide that wasn't far or fast enough: the element goes back to its place without a bounce. */
    function springBack(element) {
        const from = currentX(element);
        element.style.translate = "";
        if (!from) return;
        fly(element, element.animate([{ translate: `${from}px 0` }, { translate: "0px 0" }], { duration: 350, easing: "cubic-bezier(0.25, 1, 0.5, 1)" }));
    }

    /**
     * A skip made with a slide or a double tap, as the iPhone app makes it. The record and the title fly off the way the
     * finger went, at the speed that the finger let them go and faster from there, blurring until they vanish at the
     * edge of the screen. The next song's record and title come in from the other side once the Mac changed the song,
     * fast at first, and settle without a bounce. A browser's blur spreads in every direction, which reads as out of
     * focus, so a sideways stretch goes with it to read as speed.
     *
     * The ring of keys opens for the record (`openRing`): it breaks where the record touches it and draws back to the
     * other side until only a point is left there. The next song's ring grows back from a point on the far side of the
     * record that comes in, around it, with its keys turning into place.
     *
     * The skip reaches the Mac once the old record and title are gone, so the new song's title never shows on a record
     * that is still on its way out. `speed` is how fast the finger moved the way of the skip when it lifted, in pixels
     * per second: 0 for a double tap or a button.
     */
    function skipSong(forward, speed = 0) {
        const action = { action: forward ? "next" : "previous" };
        if (matchMedia("(prefers-reduced-motion: reduce)").matches) {
            // The record, the title and the ring go back from where a slide left them, with the slide's blur and fade.
            slideBack(currentX($("cover-wrap")));
            return transport(action);
        }
        const way = forward ? -1 : 1;
        const leaving = flyOutTime(speed);
        const mine = { way, song: `${state.title}\n${state.artist}`, sent: false, waiting: true };
        flight = mine;
        for (const part of flyingParts()) {
            const shown = Number(getComputedStyle(part.element).opacity);
            const from = currentX(part.element);
            for (const name of ["translate", "scale", "filter", "opacity"]) part.element.style.removeProperty(name);
            // A part that an earlier skip sent away, or that a slide took all the way to the edge, stays away until
            // this one lands.
            if (shown < 0.05) {
                fly(part.element, part.element.animate([{ opacity: 0 }], { duration: 1, fill: "forwards" }));
                continue;
            }
            // After a slide, it goes on from the blur that the slide left.
            const slid = 0.8 * slideFade(from) ** 2;
            fly(part.element, flyOut(part, from, way, shown, leaving, speed, slid));
        }
        followRecord();
        setTimeout(async () => {
            // Whatever the Mac answers, the next song comes in after a while.
            setTimeout(() => land(mine), 2500);
            await transport(action);
            mine.sent = true;
            // The Mac answers before the player reports its new song, and the new title lands the record (drawSong). A
            // Previous that started the same song over changes no title, so the record comes back after a short wait.
            await refreshState();
            setTimeout(() => land(mine), 350);
        }, leaving);
    }

    /** The distance that the timing of a fly-off is worked out for, about how far a record goes before it vanishes, the
     * speed that a double tap or a slow slide still sends the record off at, in pixels per second, and how many times
     * as fast as the finger the record and the title leave, so that a swipe throws them, as on the iPhone. */
    const FLY_REACH = 320, FLY_SLOWEST = 1800, FLY_THROW = 2;
    /** The speed that a fly-off starts at when the finger let go at `speed`, in pixels per second. */
    function flyStartSpeed(speed) {
        return Math.max(speed * FLY_THROW, FLY_SLOWEST);
    }
    /** How long the old record and title take to fly off when the finger let go at `speed`, in milliseconds. They start
     * at `flyStartSpeed` and end close to twice as fast, over `FLY_REACH`. */
    function flyOutTime(speed) {
        const start = flyStartSpeed(speed);
        const end = Math.max(start * 1.8, 2800);
        return Math.min(200, Math.max(50, (2 * FLY_REACH * 1000) / (start + end)));
    }
    /** How fast the next ones settle: the distance left shrinks by a factor of e every 1/SETTLE seconds, as with a
     * critically damped spring that starts with that speed, which never overshoots. */
    const SETTLE = 10;
    /** Long enough to settle within a fraction of a pixel from as far as the record comes from, in milliseconds. */
    const SETTLE_TIME = 900;
    /** The latest skip, until its song came in. */
    let flight = null;
    /** The animation that moves each flying element, which the next one replaces. */
    const flying = new Map();

    /** The record and both places of the title, with how far each flies before it vanishes and how much it blurs and
     * stretches at its fastest. A title that the Song title setting hides flies unseen. */
    function flyingParts() {
        const record = $("cover-wrap");
        return [
            { element: record, distance: record.offsetWidth * 1.05, blur: 10, stretch: 0.22 },
            { element: $("names"), distance: innerWidth * 0.6, blur: 6, stretch: 0.3 },
            { element: $("bar-names"), distance: innerWidth * 0.6, blur: 5, stretch: 0.3 },
        ];
    }

    /** Where an element is drawn across, with the finger's offset or the animation that moves it. */
    function currentX(element) {
        return parseFloat(getComputedStyle(element).translate) || 0;
    }

    /** Starts `animation` on its element in place of the one that moved it before. The new one is already applied, so
     * the old one ends without a frame in between. A fly-off that finished still holds its element away, so it stays
     * here until the next one replaces it. */
    function fly(element, animation) {
        flying.get(element)?.cancel();
        flying.set(element, animation);
    }

    /** The old song leaves: at the speed that the finger let it go, or at a brisk speed after a double tap, and faster
     * from there, always over the whole distance from where the finger left it. It blurs and stretches with the speed of
     * each moment, so a flick blurs from the first frame, and fades out at the edge. It stays away until the next song
     * lands. */
    function flyOut(part, from, way, opacity, leaving, speed, slid = 0) {
        // `start` is the first speed as a part of the average speed: along = start·u + (1 − start)·u² starts at that
        // speed and ends at 2 − start.
        const start = Math.min(1, (flyStartSpeed(speed) * leaving) / 1000 / Math.max(1, part.distance));
        const frames = [];
        for (let i = 0; i <= 10; i++) {
            const u = i / 10;
            const along = start * u + (1 - start) * u * u;
            const smear = Math.max(slid * (1 - u), ((start + 2 * (1 - start) * u) / (2 - start)) * Math.min(1, u * 6));
            frames.push({
                translate: `${from + way * part.distance * along}px 0`,
                scale: `${1 + part.stretch * smear} 1`,
                filter: `blur(${part.blur * smear}px)`,
                opacity: opacity * (1 - u ** 2.4),
            });
        }
        return part.element.animate(frames, { duration: leaving, fill: "forwards" });
    }

    /** The next song comes in from the other side: about as fast as the old one left, slowing down the closer it gets,
     * with its blur fading faster than the distance. The keyframes are closer together at the start, where it moves
     * the most. */
    function flyIn(part, way) {
        const frames = [];
        const steps = 16;
        for (let i = 0; i <= steps; i++) {
            const offset = (i / steps) ** 1.6;
            const left = i === steps ? 0 : Math.exp((-SETTLE * offset * SETTLE_TIME) / 1000);
            const smear = 0.85 * left * left;
            frames.push({
                offset,
                translate: `${-way * part.distance * left}px 0`,
                scale: `${1 + part.stretch * smear} 1`,
                filter: `blur(${part.blur * smear}px)`,
                opacity: 1 - left ** 1.8,
            });
        }
        return part.element.animate(frames, { duration: SETTLE_TIME });
    }

    /** The record's edge with a little air around it, in units of the ring's 306 wide drawing, how thick the band is
     * once it thinned to a line, as a part of its whole width, and how far the record moves until it is that thin, as
     * on the iPhone (`RingPose`). The band's inner edge draws back faster than the record comes towards it, so the
     * record never touches it on the way. Against the whole band, which is only 5 units past the record's edge, the gap
     * would open by a sixth of the ring within one more unit, which shows as a snap when the ring closes again. */
    const RECORD_EDGE = 108, RING_LINE = 0.07, RING_THIN_BY = 12;

    /** How far the ring of keys has opened for a record that is `x` pixels from the middle, as on the iPhone: `open` is
     * 0 whole, 0.5 half a circle, 1 nothing left, and `band` is how thick the band is, 1 whole and `RING_LINE` a line.
     * The band thins to a line within the first few pixels, much faster than the gap opens. The ring breaks where the
     * record's edge crosses the band's inner edge, and stays at least that open once the record is past its widest cut.
     * Half the ring is gone a fifth of the way to `reach`, and the rest by nine tenths of the way. */
    function ringOpen(x, unit, reach) {
        if (Math.abs(x) <= 0.2) return { open: 0, band: 1 };
        const d = Math.abs(x) / Math.max(unit, 0.01);
        const s = Math.min(1, d / RING_THIN_BY);
        const band = RING_LINE + (1 - RING_LINE) * (1 - s * s * (3 - 2 * s));
        const inner = 132 - 19 * band;
        let touch = 0;
        if (d > inner - RECORD_EDGE) {
            const e = Math.min(d, Math.sqrt(inner ** 2 - RECORD_EDGE ** 2));
            touch = Math.acos(Math.min(1, Math.max(-1, (inner ** 2 + e * e - RECORD_EDGE ** 2) / (2 * inner * e)))) / Math.PI;
        }
        const p = Math.min(1, Math.abs(x) / Math.max(reach * 0.9, 1));
        const along = p < 0.2 ? 0.5 * (p / 0.2) ** 1.5 : 0.5 + (0.5 * (p - 0.2)) / 0.8;
        return { open: Math.max(touch, along), band };
    }

    /** The two halves of the slice that the record breaks through, one at each end of what is left, while its card
     * keeps only its name. */
    let ringHalves = [];

    /** Draws a key's card at `angle` clockwise from the top, with its slice `width` of a whole one and `thickness` of
     * the band, and its name at `nameScale` and `name` opacity. */
    function placeCard(card, angle, width, thickness, nameScale, name) {
        card.style.left = `${(((153 + Math.sin(angle) * 132) / 306) * 100).toFixed(3)}%`;
        card.style.top = `${(((153 - Math.cos(angle) * 132) / 306) * 100).toFixed(3)}%`;
        card.style.setProperty("--turn", `${((angle * 180) / Math.PI).toFixed(2)}deg`);
        const shape = width === 1 && thickness === 1 ? CARD_SLICE : cardSlice(width, thickness);
        for (const path of card.querySelectorAll(".slice path")) path.setAttribute("d", shape);
        for (const text of card.querySelectorAll(".text")) {
            text.style.scale = nameScale.toFixed(4);
            text.style.opacity = name.toFixed(3);
        }
    }

    /** Draws the ring opened for a record `x` pixels from the middle. The gap is on the record's side, and the twelve
     * keys squeeze into the rest, each keeping its share of it, so they turn towards the far side as the gap grows and
     * back into place as it closes. The slice that the record breaks through splits in two, one half at each end, and
     * its name fades where it was. The band is a line while the ring is open, and the line thins further as what is
     * left gets short, so it ends as a point, which fades out. The names fade while the band thins, since a line has
     * no room for them. */
    function openRing(x) {
        const labels = $("ring-labels");
        const unit = (labels.offsetWidth || 306) / 306;
        const record = $("cover-wrap");
        const ring = ringOpen(x, unit, Math.min(innerWidth / 2, record.offsetWidth * 1.05));
        const left = 1 - ring.open;
        const centre = x < 0 ? 3 : 9;
        const thickness = Math.min(ring.band, left / 0.3);
        const nameScale = Math.min(0.6 + 0.4 * ring.band, left ** 0.7);
        const thin = Math.min(1, Math.max(0, (ring.band - 0.3) / 0.5));
        const names = Math.min(thin, Math.max(0, (left - 0.2) / 0.25));
        const angle = (places) => ((centre + places * left) * Math.PI) / 6;
        const cards = [...labels.children].filter((card) => !ringHalves.includes(card));
        let broken = null;
        cards.forEach((card, step) => {
            const at = ((step - centre + 18) % 12) - 6;
            const splits = at === -6 && left < 1;
            card.classList.toggle("rs-split", splits);
            if (splits) broken = card;
            placeCard(card, angle(at), left, thickness, nameScale, splits ? Math.min(thin, Math.max(0, 1 - (1 - left) * 8)) : names);
        });
        const step = broken ? String(cards.indexOf(broken)) : null;
        if (ringHalves[0]?.dataset.step !== step || !ringHalves[0]?.isConnected) {
            ringHalves.forEach((half) => half.remove());
            ringHalves = broken ? [0, 1].map(() => {
                const half = broken.cloneNode(true);
                half.classList.remove("rs-split");
                half.dataset.step = step;
                labels.append(half);
                return half;
            }) : [];
        }
        ringHalves.forEach((half, index) => placeCard(half, angle(index ? 5.75 : -5.75), left / 2, thickness, nameScale, 0));
        labels.style.opacity = String(Math.min(1, left / 0.06));
    }

    /** Puts every key back in its place, as drawKeys drew it. */
    function restRing() {
        const labels = $("ring-labels");
        ringHalves.forEach((half) => half.remove());
        ringHalves = [];
        [...labels.children].forEach((card, step) => {
            card.classList.remove("rs-split");
            placeCard(card, (step * Math.PI) / 6, 1, 1, 1, 1);
            card.style.setProperty("--turn", `${step * 30}deg`);
            for (const text of card.querySelectorAll(".text")) {
                text.style.removeProperty("scale");
                text.style.removeProperty("opacity");
            }
        });
        labels.style.removeProperty("opacity");
    }

    /** The frame loop that opens the ring for the record while the record moves: slid by a finger, flying off after a
     * skip, waiting off screen for the next song, coming in, or springing back. It stops once the record is back in
     * the middle and nothing moves it. */
    let ringFollow = 0;
    function followRecord() {
        const labels = $("ring-labels");
        labels.classList.add("ring-moving");
        if (ringFollow) return;
        const frame = () => {
            const record = $("cover-wrap");
            const x = currentX(record);
            const moving = x !== 0 || flying.get(record)?.playState === "running" || flight !== null;
            if (moving) {
                openRing(x);
                ringFollow = requestAnimationFrame(frame);
                return;
            }
            ringFollow = 0;
            restRing();
            labels.classList.remove("ring-moving");
        };
        ringFollow = requestAnimationFrame(frame);
    }

    /** The next song came, or the wait is over: the record and the title come in, once for each skip, and the ring
     * grows back around the record as it comes in (`followRecord`). */
    function land(mine) {
        if (flight !== mine || !mine.waiting) return;
        mine.waiting = false;
        for (const part of flyingParts()) fly(part.element, flyIn(part, mine.way));
        followRecord();
        setTimeout(() => { if (flight === mine) flight = null; }, SETTLE_TIME);
    }

    /** From the start, as the iPhone app does it: a song that plays fades out over 2 seconds, moves to its start while
     * silent, and plays from there at the third second. A paused song starts from its beginning at once. A tap on the
     * record or on Play meanwhile keeps the song playing where it is. */
    let startingOver = null;
    function startOverCalmly(played) {
        stopStartingOver(false);
        if (!played) {
            // The first tap of the pair already plays it.
            if (!state.playing) setPlaying(true);
            return transport({ action: "seek", seconds: 0 });
        }
        // The first tap of the pair already paused it, which the Mac's player fades.
        if (state.playing) setPlaying(false);
        const timers = [];
        startingOver = timers;
        timers.push(setTimeout(() => {
            state.position = 0;
            stateAt = performance.now();
            transport({ action: "seek", seconds: 0 });
            timers.push(setTimeout(() => {
                startingOver = null;
                setPlaying(true);
            }, 1000));
        }, 2000));
    }

    /** Stops From the start halfway; `play` plays the song where it is. */
    function stopStartingOver(play) {
        if (!startingOver) return false;
        startingOver.forEach(clearTimeout);
        startingOver = null;
        if (play) setPlaying(true);
        return true;
    }

    /**
     * A slide left or right on the BPM changes the tempo by 1% every 6 points, and a double tap sets it back to 100%. A
     * swipe up on the BPM doubles the number and a swipe down halves it, for a tempo that was read at the wrong octave;
     * the tempo that plays stays. The way the finger goes first decides between the two.
     */
    function tempoSlider() {
        const value = $("speed-value");
        let slide = null;
        let lastTap = 0;
        value.addEventListener("pointerdown", (event) => {
            if (event.button > 0) return;
            value.setPointerCapture(event.pointerId);
            slide = { x: event.clientX, y: event.clientY, speed, moved: false, vertical: false, at: event.timeStamp };
            value.classList.add("sliding");
        });
        value.addEventListener("pointermove", (event) => {
            if (!slide || slide.vertical) return;
            const dx = event.clientX - slide.x, dy = event.clientY - slide.y;
            if (!slide.moved && Math.hypot(dx, dy) > 6) {
                if (state?.bpm && Math.abs(dy) > Math.abs(dx)) {
                    slide.vertical = true;
                    return;
                }
                slide.moved = true;
            }
            if (slide.moved) setSpeed(slide.speed + dx / 600);
        });
        const end = () => {
            slide = null;
            value.classList.remove("sliding");
        };
        value.addEventListener("pointerup", (event) => {
            const ended = slide;
            const tapped = slide && !slide.moved && !slide.vertical;
            end();
            if (ended?.vertical) {
                // A short flick counts as well as a longer swipe.
                const dy = event.clientY - ended.y, fast = Math.abs(dy) / Math.max(1, event.timeStamp - ended.at) > 0.3;
                if (Math.abs(dy) > 20 || (fast && Math.abs(dy) > 8)) scaleBPM(dy < 0);
                return;
            }
            if (!tapped) return;
            if (event.timeStamp - lastTap < 350) {
                lastTap = 0;
                setSpeed(1);
            } else lastTap = event.timeStamp;
        });
        value.addEventListener("pointercancel", end);
        value.addEventListener("keydown", (event) => {
            const step = { ArrowLeft: -0.01, ArrowDown: -0.01, ArrowRight: 0.01, ArrowUp: 0.01 }[event.key];
            if (!step) return;
            event.preventDefault();
            setSpeed(speed + step);
        });
    }

    // MARK: Instruments

    /** Volumes of the instruments that don't play at 100%, from 0 to 150%, as a scroll over a circle sets them in the HUD. */
    let volumes = {};
    const volumeOf = (name) => volumes[name] ?? 1;
    // The ring around a circle sweeps 270° from 0 to 150%, with a tick at 100%, as in the HUD.
    const SWEEP = 0.75, RADIUS = 21, AROUND = 2 * Math.PI * RADIUS;

    /** How far the Mac separated the song when the circles were drawn. */
    let drawnSeparating = null;

    /**
     * The circles are made once and updated in place, so a hold or a slide keeps its button under the finger. While
     * the Mac separates the song for a muted instrument, the instrument still plays, so its circle keeps its usual look
     * with a faint full ring and the progress in honey around it, and looks muted only once its stem stops.
     */
    function drawStems() {
        const row = $("stems");
        if (!row.children.length) row.append(...STEMS.map(stemButton));
        const separating = state?.separating ?? null;
        drawnSeparating = separating;
        for (const button of row.children) {
            const stem = STEMS.find((s) => s.name === button.dataset.stem);
            const on = !muted.has(stem.name);
            const volume = volumeOf(stem.name);
            // A muted instrument still plays while its stem is separated, so it keeps the look of one that plays. The
            // progress shows in the Instruments header, apart from the volume rings.
            const pending = !on && separating != null;
            button.classList.toggle("muted", !on && !pending);
            button.setAttribute("aria-pressed", String(on));
            button.setAttribute("aria-label", `${stem.label} ${Math.round(volume * 100)}%`);
            button.querySelector(".arc").setAttribute("stroke-dasharray", `${(Math.min(1.5, volume) / 1.5) * SWEEP * AROUND} ${AROUND}`);
            button.style.setProperty("--ring-dark", ringColor(stem, volume, true));
            button.style.setProperty("--ring-light", ringColor(stem, volume, false));
            // The orb is as lit as the volume: towards an unlit disc below 100%, a brighter centre and glow above it.
            const lit = Math.min(1.5, Math.max(0, volume)), disc = button.querySelector(".disc");
            disc.style.setProperty("--mix", `${(30 * lit).toFixed(1)}%`);
            disc.style.setProperty("--face", `${((0.4 + 0.6 * Math.min(1, lit)) * 100).toFixed(1)}%`);
            // The palette doubles the glow of the other orbs.
            disc.style.setProperty("--glow", `${Math.min(100, 100 * lit).toFixed(1)}%`);
            const percent = button.classList.contains("adjusting") || Math.abs(volume - 1) > 0.001;
            button.querySelector(".name").textContent = percent ? `${Math.round(volume * 100)}%` : stem.label;
        }
        $("play-all").hidden = muted.size === 0 && STEMS.every((s) => Math.abs(volumeOf(s.name) - 1) < 0.001);
        const waiting = separating != null && (muted.size > 0 || STEMS.some((s) => Math.abs(volumeOf(s.name) - 1) > 0.001));
        $("separating").hidden = !waiting;
        if (waiting) $("separating").style.setProperty("--done", `${(Math.max(0.04, Math.min(1, separating)) * 100).toFixed(1)}%`);
        drawTranscribeLabel();
        drawTranscribePill();
    }

    function stemButton(stem) {
        const button = document.createElement("button");
        button.className = "stem";
        button.dataset.stem = stem.name;
        button.style.setProperty("--hue", stem.hue);
        button.style.setProperty("--tone-dark", srgb(...stem.dark));
        button.style.setProperty("--tone-light", srgb(...stem.light));
        const box = document.createElement("span");
        box.className = "vbox";
        const ring = svgElement("svg", { class: "vring", viewBox: "0 0 48 48", "aria-hidden": "true" });
        ring.append(svgElement("circle", { class: "track", cx: 24, cy: 24, r: RADIUS, transform: "rotate(135 24 24)", "stroke-dasharray": `${SWEEP * AROUND} ${AROUND}` }));
        ring.append(svgElement("circle", { class: "arc", cx: 24, cy: 24, r: RADIUS, transform: "rotate(135 24 24)" }));
        const tick = ((135 + 270 / 1.5) * Math.PI) / 180;
        ring.append(svgElement("line", { class: "tick", x1: 24 + Math.cos(tick) * 18.5, y1: 24 + Math.sin(tick) * 18.5, x2: 24 + Math.cos(tick) * 23.5, y2: 24 + Math.sin(tick) * 23.5 }));
        const disc = document.createElement("span");
        disc.className = "disc";
        disc.append(icon(stem.symbol));
        box.append(ring, disc);
        const name = document.createElement("span");
        name.className = "name";
        name.textContent = stem.label;
        button.append(box, name);
        // A tap mutes or plays the stem, a slide up or down changes its volume, and holding it plays only that stem,
        // as Option-click does in the HUD. A second tap within 350 ms sets it back to 100% and playing, and the first
        // tap still mutes at once, since waiting to tell the two apart would delay every tap.
        let press = null;
        let skipClick = false;
        let tappedAt = -Infinity;
        button.addEventListener("pointerdown", (event) => {
            if (event.button > 0) return;
            button.setPointerCapture(event.pointerId);
            press = { y: event.clientY, volume: volumeOf(stem.name), sliding: false, solo: false };
            press.timer = setTimeout(() => {
                if (!press || press.sliding) return;
                press.solo = true;
                setStems(new Set(STEMS.map((s) => s.name).filter((n) => n !== stem.name)));
                navigator.vibrate?.(10);
            }, 450);
        });
        button.addEventListener("pointermove", (event) => {
            if (!press || press.solo) return;
            if (!press.sliding) {
                if (Math.abs(press.y - event.clientY) < 8) return;
                press.sliding = true;
                press.y = event.clientY;
                clearTimeout(press.timer);
                button.classList.add("adjusting");
            }
            // 150 points of travel for 100%, and a catch at 100% on the way through.
            let volume = Math.round(Math.max(0, Math.min(1.5, press.volume + (press.y - event.clientY) / 150)) * 100) / 100;
            if (Math.abs(volume - 1) < 0.03) volume = 1;
            if (volume === volumeOf(stem.name)) return;
            if (volume === 1) delete volumes[stem.name];
            else volumes[stem.name] = volume;
            drawStems();
            sendVolume(stem.name);
        });
        const release = () => {
            if (!press) return;
            clearTimeout(press.timer);
            skipClick = press.sliding || press.solo;
            press = null;
            button.classList.remove("adjusting");
            drawStems();
        };
        button.addEventListener("pointerup", release);
        button.addEventListener("pointercancel", release);
        button.oncontextmenu = (event) => event.preventDefault();
        button.onclick = () => {
            if (skipClick) {
                skipClick = false;
                return;
            }
            const next = new Set(muted);
            if (performance.now() - tappedAt < 350) {
                tappedAt = -Infinity;
                next.delete(stem.name);
                if (volumeOf(stem.name) !== 1) {
                    delete volumes[stem.name];
                    sendVolume(stem.name);
                }
                navigator.vibrate?.(10);
                return setStems(next);
            }
            tappedAt = performance.now();
            next.has(stem.name) ? next.delete(stem.name) : next.add(stem.name);
            // Every stem muted plays nothing, so the last one stays on.
            if (next.size === STEMS.length) return;
            setStems(next);
        };
        return button;
    }

    function setStems(next) {
        muted = next;
        clearFailures();
        drawStems();
        live({ stems: STEMS.map((s) => s.name).filter((n) => !muted.has(n)) });
    }

    const volumeTimers = {};
    /** Sends an instrument's volume at most every 120 ms while a finger slides over it. */
    function sendVolume(name) {
        touched = Date.now();
        drawSaveAndNotes();
        if (volumeTimers[name]) return;
        volumeTimers[name] = setTimeout(async () => {
            volumeTimers[name] = null;
            try {
                await api("/api/volume", { stem: name, volume: volumeOf(name) });
                touched = Date.now();
            } catch (error) {
                $("song-error").textContent = error.message;
                $("song-error").hidden = false;
            }
        }, 120);
    }

    // MARK: Changes to the song that plays on the Mac

    let liveTimer = null;
    let livePending = {};
    /** Sends a change to the Mac at once, and the changes that follow it within 250 ms together after that, so a run of
     * taps or a slide sends a few requests and the first one is heard without waiting. */
    function live(change) {
        touched = Date.now();
        drawSaveAndNotes();
        livePending = { ...livePending, ...change };
        if (liveTimer) return;
        sendLive();
        liveTimer = setTimeout(function next() {
            if (!Object.keys(livePending).length) return (liveTimer = null);
            sendLive();
            liveTimer = setTimeout(next, 250);
        }, 250);
    }

    async function sendLive() {
        const body = livePending;
        livePending = {};
        try {
            await follow(await api("/api/live", body));
            touched = Date.now();
            refreshState();
        } catch (error) {
            if (error.message === "Stopped") return;
            $("song-error").textContent = error.message;
            $("song-error").hidden = false;
        }
    }

    // MARK: Play, pause and seek on the Mac

    /** Where a finger that slides over the waveform shows the song, until it lifts and the song moves there. */
    let scrubTime = null;
    /** The player's position, moved on from the last state by the time since, while the song plays. */
    function macPosition() {
        if (scrubTime != null) return scrubTime;
        if (state?.position == null) return null;
        // A Mac that stopped answering isn't known to play on.
        const until = offlineSince ? Math.max(stateAt, offlineSince) : performance.now();
        const since = state.playing ? ((until - stateAt) / 1000) * (state.speed || 1) : 0;
        let position = state.position + since;
        // The Mac goes back to the start of a loop at its end, which the next state tells up to 1.5 seconds later.
        const loop = currentLoop();
        if (loop && loop.end != null && loop.end > loop.start && state.position <= loop.end + 0.05 && position > loop.end) {
            position = loop.start + ((position - loop.start) % (loop.end - loop.start));
        }
        return Math.min(position, state.duration ?? Infinity);
    }

    /** The moment that is heard: the phone plays the Mac's sound a little later than the Mac makes it. The waveform,
     * the clocks and the loop button go by it, as the notes and the lock screen do. */
    function heardPosition() {
        const position = macPosition();
        if (position == null || scrubTime != null || output !== "phone" || !state?.playing) return position;
        return Math.max(0, position - player.lag() * (state.speed || 1));
    }

    function drawTransport() {
        if (!open || !state) return;
        $("mac-play-icon").style.setProperty("--symbol", symbol(state.playing ? "pause.fill" : "play.fill"));
        $("mac-play").setAttribute("aria-label", state.playing ? "Pause" : "Play");
        $("cover-wrap").classList.toggle("playing", Boolean(state.playing));
        $("cover-wrap").setAttribute("aria-label", state.playing ? "Pause" : "Play");
        $("record-glyph").style.setProperty("--symbol", symbol(state.playing ? "pause.fill" : "play.fill"));
        const position = macPosition();
        const duration = songDuration();
        const known = position != null && duration > 0;
        $("transport").classList.toggle("unknown", !known);
        $("loop-button").disabled = !known || !state.seekable;
        if (known) {
            $("mac-elapsed").textContent = clock(position);
            $("mac-left").textContent = `−${clock(Math.max(0, duration - position))}`;
        }
        drawLoopControls();
        loadWave();
        drawWave();
        if (sheet) {
            sheet.setTime(Math.max(0, (position ?? 0) - (output === "phone" ? player.lag() : 0)));
            sheet.setPlaying(Boolean(state.playing), speed);
        }
    }

    /** Play, pause and the moves reach the Mac one at a time, in the order they were made here, so a tap that is taken
     * back right away, or taken back before a skip, is never applied after it. */
    let transportQueue = Promise.resolve();
    function transport(body) {
        transportAt = performance.now();
        const sent = transportQueue.then(() => sendTransport(body));
        transportQueue = sent;
        return sent;
    }

    async function sendTransport(body) {
        try {
            await api("/api/transport", body);
        } catch (error) {
            // The Mac says why it did nothing, like a player that can't move the song. A Mac that doesn't answer
            // already shows its own line.
            if (!offlineSince) {
                $("song-error").textContent = error.message;
                $("song-error").hidden = false;
                setTimeout(() => { if (!offlineSince) $("song-error").hidden = true; }, 6000);
            }
        } finally {
            setTimeout(refreshState, 300);
        }
    }

    // MARK: Waveform and region loop

    /** The levels of the song as the HUD keeps them: 50 a second, one byte each, 0 for a moment not heard yet. */
    let wave = null;
    let waveVersion = null;
    let waveLoading = false;
    const songDuration = () => state?.duration || wave?.duration || 0;

    function bytes(base64) {
        const text = atob(base64);
        const levels = new Uint8Array(text.length);
        for (let i = 0; i < text.length; i++) levels[i] = text.charCodeAt(i);
        return levels;
    }

    /** The waveform grows to fit two or three lanes, and names the instrument of each row that has one. The mix of
     * more than three instruments has no name: the instruments' circles show which ones play. */
    function drawLaneNames(rows) {
        const element = $("wave");
        element.classList.toggle("lanes-2", rows.length === 2);
        element.classList.toggle("lanes-3", rows.length === 3);
        const names = $("wave-lanes");
        const key = rows.map((row) => row.key).join(",");
        if (names.dataset.lanes === key) return;
        names.dataset.lanes = key;
        names.replaceChildren(...rows.flatMap((row, index) => {
            const stem = STEMS.find((s) => s.name === row.name);
            if (!stem) return [];
            const pill = document.createElement("span");
            pill.className = "lane-name";
            pill.textContent = stem.label;
            pill.style.setProperty("--hue", stem.hue);
            // Vocals and Other share a hue and differ in chroma, so the pill keeps the instrument's chroma.
            pill.style.setProperty("--chroma", (stem.dark[1] / 0.13).toFixed(3));
            // Each pill sits at the top of its waveform: the waveforms share the height, with 4 points between them.
            pill.style.top = `calc((100% - ${(rows.length - 1) * 4}px) / ${rows.length} * ${index} + ${index * 4 + 2}px)`;
            return [pill];
        }));
    }

    /**
     * The heights of the bars from the levels that the Mac sends, as the iPhone app and the Mac's HUD work them out in
     * WaveLevels.swift: the loudness around each moment, mostly over a second and partly over a tenth of one, spread
     * between the quiet and the loud ends of the song, partly by decibels and partly by the share of the song that is
     * quieter. An instrument's lane is on the song's scale, stretched over more decibels, and the bleed of the other
     * instruments under it draws as silence. A height is from 0 to 1, 0 for silence and -1 for a moment not heard yet.
     */
    const WaveLevels = (() => {
        const SILENCE = -60, FLOOR = 0.06, LANE_RANGE = 36, BLEED = 45;
        /** A level from the Mac, the square root of an RMS and 0 for a moment not heard yet, as a mean square or -1. */
        const meanSquare = (byte) => (byte ? (0.7 * ((byte - 1) / 254) ** 2) ** 2 : -1);

        function loudness(levels, rate) {
            const n = levels.length;
            const squares = Array.from(levels, meanSquare);
            const sums = new Float64Array(n + 1), counts = new Int32Array(n + 1);
            for (let i = 0; i < n; i++) {
                const heard = squares[i] >= 0;
                sums[i + 1] = sums[i] + (heard ? squares[i] : 0);
                counts[i + 1] = counts[i] + (heard ? 1 : 0);
            }
            const decibels = (i, width) => {
                const from = Math.max(0, i - Math.floor(width / 2)), to = Math.min(n, i - Math.floor(width / 2) + width);
                const heard = counts[to] - counts[from];
                return heard ? 10 * Math.log10(Math.max((sums[to] - sums[from]) / heard, 1e-12)) : -120;
            };
            const slow = Math.max(1, Math.round(rate)), fast = Math.max(1, Math.round(rate * 0.1));
            const out = new Float32Array(n);
            for (let i = 0; i < n; i++) {
                if (squares[i] < 0) {
                    out[i] = NaN;
                    continue;
                }
                const short = decibels(i, fast);
                out[i] = short <= SILENCE ? -120 : 0.7 * decibels(i, slow) + 0.3 * short;
            }
            return out;
        }

        function scaleOf(loud) {
            const sorted = Float32Array.from(loud.filter((value) => value > SILENCE)).sort();
            if (!sorted.length) return null;
            const at = (share) => sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * share))];
            const high = at(0.99);
            return { sorted, high, low: Math.min(at(0.05), high - 12), weight: 0.5 * Math.min(1, Math.max(0, (at(0.9) - at(0.1)) / 3)) };
        }

        /** The share of the song's moments that are as loud as `value` or quieter. */
        function share(scale, value) {
            let lower = 0, upper = scale.sorted.length;
            while (lower < upper) {
                const middle = (lower + upper) >> 1;
                if (scale.sorted[middle] <= value) lower = middle + 1;
                else upper = middle;
            }
            return lower / scale.sorted.length;
        }

        function heights(loud, scale, lane) {
            const out = new Float32Array(loud.length);
            if (!scale) {
                for (let i = 0; i < loud.length; i++) out[i] = Number.isNaN(loud[i]) ? -1 : 0;
                return out;
            }
            const low = lane ? scale.low + (scale.high - LANE_RANGE - scale.low) / 2 : scale.low;
            const gate = lane ? Math.max(SILENCE, scale.high - BLEED) : SILENCE;
            const span = Math.max(0.001, scale.high - low);
            for (let i = 0; i < loud.length; i++) {
                const value = loud[i];
                if (Number.isNaN(value)) out[i] = -1;
                else if (value <= gate) out[i] = 0;
                else {
                    const straight = Math.min(1, Math.max(0, (value - low) / span));
                    out[i] = FLOOR + (1 - FLOOR) * ((1 - scale.weight) * straight + scale.weight * share(scale, value));
                }
            }
            return out;
        }

        /** The song's heights, and the scale that its lanes share. */
        function song(levels, rate) {
            const loud = loudness(levels, rate);
            const scale = scaleOf(loud);
            return { heights: heights(loud, scale, false), scale };
        }

        const lane = (levels, rate, scale) => heights(loudness(levels, rate), scale, true);
        return { song, lane };
    })();

    /** The heights of the song's bars, worked out once for the waveform that is loaded. */
    function songHeights() {
        if (!wave) return null;
        wave.shown ??= WaveLevels.song(wave.levels, wave.rate);
        return wave.shown;
    }

    /** The heights of an instrument's lane, or of a few instruments played together, on the song's scale. */
    function laneHeights(row) {
        row.shown ??= WaveLevels.lane(row.levels, wave.rate, songHeights()?.scale ?? null);
        return row.shown;
    }

    /** The mixed rows of more than three instruments, by their names, for the waveform that is loaded. */
    const mixes = new Map();

    /**
     * The rows of the waveform: the whole song, or the instruments that play while others are off, as the iPhone app
     * shows them. One instrument fills the waveform, two or three get a lane each, and four or more share one row of
     * their mix. Every row is on the song's scale, so the instruments compare with the song and with each other.
     */
    function waveRows() {
        const lanes = wave?.lanes ?? [];
        const playing = lanes.filter((lane) => !muted.has(lane.name) && volumeOf(lane.name) > 0.01);
        if (!playing.length || playing.length === lanes.length) return [{ key: "song", levels: songHeights()?.heights }];
        if (playing.length <= 3) return playing.map((lane) => ({ key: lane.name, name: lane.name, levels: laneHeights(lane) }));
        const key = playing.map((lane) => lane.name).join(",");
        if (!mixes.has(key)) mixes.set(key, { levels: mixLevels(playing) });
        return [{ key: `mix ${key}`, levels: laneHeights(mixes.get(key)) }];
    }

    /** The levels of instruments played together. A level is the square root of an RMS, and the RMS of sounds played
     * together is close to the square root of the sum of their squares. */
    function mixLevels(lanes) {
        const length = Math.max(...lanes.map((lane) => lane.levels.length));
        const mixed = new Uint8Array(length);
        for (let j = 0; j < length; j++) {
            let power = 0;
            let heard = false;
            for (const lane of lanes) {
                const level = lane.levels[j] ?? 0;
                if (!level) continue;
                heard = true;
                power += ((level - 1) / 254) ** 4;
            }
            if (heard) mixed[j] = Math.round(1 + Math.sqrt(Math.min(1, Math.sqrt(power))) * 254);
        }
        return mixed;
    }

    async function loadWave() {
        if (waveLoading || !state || (state.wave ?? null) === waveVersion) return;
        const version = state.wave ?? null;
        if (version === null) {
            wave = null;
            waveVersion = null;
            mixes.clear();
            return;
        }
        waveLoading = true;
        try {
            const answer = await api("/api/waveform");
            const levels = bytes(answer.levels);
            // The row of each instrument while some are off, in the order of the instruments' circles.
            const order = STEMS.map((stem) => stem.name);
            const lanes = (answer.lanes ?? [])
                .filter((lane) => order.includes(lane.name))
                .sort((a, b) => order.indexOf(a.name) - order.indexOf(b.name))
                .map((lane) => ({ ...lane, levels: bytes(lane.levels) }));
            wave = { duration: answer.duration, rate: answer.rate, levels, lanes };
            waveVersion = version;
            mixes.clear();
            drawWave(true);
        } catch {
            // The waveform stays as it was, and the next state asks again.
        } finally {
            waveLoading = false;
        }
    }

    /** A loop changed here a moment ago, which answers about the Mac's state from before the change don't undo. */
    let loopOverride = null;
    function currentLoop() {
        if (loopOverride && performance.now() - loopOverride.at < 2500) return loopOverride.loop;
        return state?.loop ?? null;
    }
    function changeLoop(loop) {
        loopOverride = { at: performance.now(), loop };
        drawLoopControls();
        drawWave(true);
    }

    // MARK: Zoom

    /** How many times the waveform is magnified, 1 for the whole song. A close-up follows the playhead and holds still
     * around a loop that fits in it, as the HUD's does. */
    let zoom = 1;
    let zoomAnimation = null;
    /** The zoom came from a loop made here, and clearing the loop shows the whole song again. */
    let autoZoomed = false;
    let zoomSong = null;
    /** Where the close-up stays while a finger works on the waveform, so the bars don't slide under it, and where it
     * slides back from once the finger lifts. */
    let frozenFrom = null;
    let released = null;
    /** The shortest part of the song that a close-up shows, in seconds. */
    const SHORTEST_VIEW = 2;
    const easeOut = (t) => 1 - (1 - t) ** 3;

    function currentZoom() {
        if (!zoomAnimation) return zoom;
        const t = (performance.now() - zoomAnimation.at) / 300;
        if (t >= 1) {
            zoomAnimation = null;
            return zoom;
        }
        // On a logarithmic scale, so that each doubling takes the same time.
        return Math.exp(Math.log(zoomAnimation.from) + (Math.log(zoom) - Math.log(zoomAnimation.from)) * easeOut(t));
    }

    function setZoom(value, animated) {
        const next = Math.min(Math.max(1, songDuration() / SHORTEST_VIEW), Math.max(1, value));
        if (animated && Math.abs(next - zoom) > 0.01) zoomAnimation = { from: currentZoom(), at: performance.now() };
        zoom = next;
        drawWave(true);
    }

    /** The part of the song that the waveform shows: its start and its length, in seconds. */
    function viewRange() {
        const duration = songDuration();
        const factor = currentZoom();
        if (factor <= 1.001 || !duration) return { from: 0, span: duration };
        const span = duration / factor;
        let from = frozenFrom;
        if (from == null) {
            const loop = currentLoop();
            from = loop?.end != null && loop.end - loop.start <= span * 0.9
                ? (loop.start + loop.end) / 2 - span / 2
                : (heardPosition() ?? 0) - span / 2;
            if (released) {
                const t = (performance.now() - released.at) / 350;
                if (t >= 1) released = null;
                else from = released.from + (from - released.from) * easeOut(t);
            }
        }
        return { from: Math.min(Math.max(0, from), duration - span), span };
    }

    /** A loop of 2 seconds or more made here fills most of the waveform, since a loop that long was made on purpose. */
    function zoomToLoop(loop) {
        const duration = songDuration();
        if (!duration || loop?.end == null || loop.end - loop.start < 2) return;
        const target = duration / ((loop.end - loop.start) / 0.8);
        if (target < 1.25) return;
        autoZoomed = true;
        setZoom(target, true);
    }

    function zoomOut() {
        autoZoomed = false;
        setZoom(1, true);
    }

    let drawnStrip = null;
    /** The strip of the whole song under a close-up, like the HUD's: the bars of the whole song, the part played in
     * honey, the loop, and a box around the part that the close-up shows. Its bars are drawn again only when one of
     * them changes colour or the loop moves. */
    function drawZoomMap(from, span, duration, position, loop) {
        const map = $("zoom-map");
        const zoomed = span < duration - 0.01;
        map.classList.toggle("on", zoomed);
        if (!zoomed) return;
        const box = map.getBoundingClientRect();
        if (!box.width) return;
        // The box covers only the part of the song in the close-up, and stays wide enough to see.
        const boxWidth = Math.min(box.width, Math.max(6, (span / duration) * box.width));
        const left = Math.min(Math.max(0, (from / duration) * box.width), box.width - boxWidth);
        $("zoom-window").style.left = `${left}px`;
        $("zoom-window").style.width = `${boxWidth}px`;
        const canvas = $("zoom-canvas");
        const ratio = window.devicePixelRatio || 1;
        const width = Math.round(box.width * ratio), height = Math.round(box.height * ratio);
        const step = 3 * ratio, barWidth = 1.6 * ratio;
        const count = Math.max(1, Math.floor(width / step));
        const played = Math.floor((position / duration) * count);
        const key = `${width}x${height} ${played} ${waveVersion} ${loop?.start} ${loop?.end}`;
        if (key === drawnStrip) return;
        drawnStrip = key;
        if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
        }
        const context = canvas.getContext("2d");
        context.clearRect(0, 0, width, height);
        const css = getComputedStyle(document.documentElement);
        const ink = css.getPropertyValue("--ink").trim(), honey = css.getPropertyValue("--honey").trim();
        if (loop?.end != null) {
            const a = (loop.start / duration) * width, b = (loop.end / duration) * width;
            context.globalAlpha = 0.22;
            context.fillStyle = honey;
            context.fillRect(a, 0, Math.max(1, b - a), height);
        }
        const levels = songHeights()?.heights;
        for (let k = 0; k < count; k++) {
            let level = -1;
            if (levels?.length) {
                const a = Math.floor((k / count) * levels.length), b = Math.max(a + 1, Math.floor(((k + 1) / count) * levels.length));
                for (let j = a; j < b && j < levels.length; j++) level = Math.max(level, levels[j]);
            }
            if (level < 0) continue;
            const bar = Math.max(ratio, level * height);
            context.fillStyle = k <= played ? honey : ink;
            context.globalAlpha = k <= played ? 0.8 : 0.2;
            context.fillRect(Math.round(k * step + (step - barWidth) / 2), (height - bar) / 2, barWidth, bar);
        }
        context.globalAlpha = 1;
    }

    /** The end of the loop whose tab was tapped: the buttons beside play move it while it is picked. */
    let pickedEnd = null;
    /** Moves an end as far as the Mac lets it: inside the song, and a quarter of a second from the other end. */
    function clampEnd(loop, end, time) {
        const duration = songDuration();
        return end === "start" ? Math.min(Math.max(0, time), (loop.end ?? duration) - 0.25) : Math.max(Math.min(duration, time), loop.start + 0.25);
    }

    const precise = (t) => `${Math.floor(t / 60)}:${(t % 60).toFixed(2).padStart(5, "0")}`;

    function drawLoopControls() {
        const loop = currentLoop();
        // An end that went away can't stay picked.
        if (!loop || (pickedEnd === "end" && loop.end == null)) pickedEnd = null;
        const button = $("loop-button");
        button.classList.toggle("started", Boolean(loop && loop.end == null));
        button.classList.toggle("on", Boolean(loop && loop.end != null));
        button.setAttribute("aria-label", !loop ? "Start loop" : loop.end == null ? "End loop" : "Clear loop");
        // A loop of the whole song repeats it, as Repeat song does on the iPhone, with its symbol on the button and on
        // the record.
        const repeating = wholeSongLooped(loop);
        $("loop-icon").style.setProperty("--symbol", symbol(repeating ? "repeat.1" : "repeat"));
        $("cover-wrap").classList.toggle("repeat", repeating);
        // The buttons beside play move the picked end of the loop, or the song by 5 seconds, or play the previous or
        // the next song, as Skip buttons says.
        const songs = skipPair() === "songs";
        $("back-icon").style.setProperty("--symbol", symbol(pickedEnd ? "chevron.left" : songs ? "backward.end" : "gobackward.5"));
        $("forward-icon").style.setProperty("--symbol", symbol(pickedEnd ? "chevron.right" : songs ? "forward.end" : "goforward.5"));
        const name = pickedEnd === "start" ? "loop start" : "loop end";
        $("mac-back").setAttribute("aria-label", pickedEnd ? `Move ${name} earlier` : songs ? "Previous song" : "Back 5 seconds");
        $("mac-forward").setAttribute("aria-label", pickedEnd ? `Move ${name} later` : songs ? "Next song" : "Forward 5 seconds");
        // The skip buttons look off while they can't act, but they still take touches, so that a swipe flips a pair
        // that can't seek, like a song that streams, to the songs.
        const seekable = Boolean(state?.seekable) && macPosition() != null && songDuration() > 0;
        for (const id of ["mac-back", "mac-forward"]) {
            const off = pickedEnd || !songs ? !seekable : !state?.title;
            $(id).classList.toggle("off", off);
            $(id).setAttribute("aria-disabled", String(off));
        }
        const time = loop && pickedEnd ? (pickedEnd === "start" ? loop.start : loop.end) : null;
        $("loop-time").textContent = time != null
            ? `${pickedEnd === "start" ? "A" : "B"} ${precise(time)}`
            : loop?.end != null ? `${clock(loop.start)} – ${clock(loop.end)}` : "";
        drawSaveAndNotes();
    }

    /** Every frame while the song view shows: the playhead, the clocks and the bars that changed colour. */
    function tick() {
        if (!state) return;
        const position = heardPosition();
        const duration = songDuration();
        if (position != null && duration > 0) {
            $("mac-elapsed").textContent = clock(position);
            $("mac-left").textContent = `−${clock(Math.max(0, duration - position))}`;
        }
        drawWave();
    }

    /** A failed loop or output action: the icon button turns red, and the error shows over the bar. */
    function failIcon(button, error) {
        button.classList.add("failed");
        $("song-error").textContent = error.message;
        $("song-error").hidden = false;
        setTimeout(() => button.classList.remove("failed"), 6000);
    }

    let drawnBars = null;
    /** The rows that the waveform shows, and the song they belong to. */
    let shownRows = null;
    /** The rows that showed before the instruments changed, and when they changed: the new rows grow out of them. */
    let rowChange = null;
    const ROW_CHANGE = 300;
    /** The waveform moved with the sound on the last frame, so it is drawn once more when the sound stops moving it. */
    let waveMoved = false;
    const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
    const darkScheme = matchMedia("(prefers-color-scheme: dark)");

    /**
     * The waveform as bars, the part played in ink and the rest faded, with the loop in honey. The canvas is drawn
     * again only when a bar changes colour, the loop or the close-up moves, or `force` asks. A bar stands for the same
     * moment of the song while a close-up slides, so the bars move with the song instead of changing in place.
     *
     * While the sound plays on the phone, the part around the playhead pulses with the beats that are heard, as in the
     * iPhone app: the light at the playhead flares on each hit, and the columns just before it swell a little and turn
     * honey. Nothing moves while the song is paused, with Reduce Motion, or while the sound plays on the Mac, whose
     * state carries no level.
     */
    function drawWave(force = false) {
        const canvas = $("wave-canvas");
        const box = $("wave").getBoundingClientRect();
        const duration = songDuration();
        if (!box.width || !duration) return;
        const { from, span } = viewRange();
        const xOf = (time) => ((time - from) / span) * box.width;
        const position = heardPosition() ?? 0;
        const head = xOf(Math.min(position, duration));
        $("playhead").style.transform = `translateX(${head}px)`;
        $("playhead").style.visibility = head < -1 || head > box.width + 1 ? "hidden" : "";
        drawEnds(box.width, xOf);
        if (force) drawnStrip = null;
        drawZoomMap(from, span, duration, position, currentLoop());
        const ratio = window.devicePixelRatio || 1;
        const width = Math.round(box.width * ratio), height = Math.round(box.height * ratio);
        const step = 3 * ratio, barWidth = 2 * ratio;
        const count = Math.max(1, Math.floor(width / step));
        const slot = span / count;
        const played = Math.floor(position / slot);
        const loop = currentLoop();
        const rows = waveRows();
        const rowsKey = rows.map((row) => row.key).join("|");
        const songKey = `${state?.title} ${duration.toFixed(1)}`;
        if (shownRows?.key !== rowsKey || shownRows?.song !== songKey) {
            // Other instruments grow out of the bars that showed before; a new song shows its bars at once.
            rowChange = shownRows?.song === songKey ? { rows: shownRows.rows, at: performance.now() } : null;
            drawLaneNames(rows);
            force = true;
        }
        shownRows = { key: rowsKey, song: songKey, rows };
        const change = rowChange ? Math.min(1, (performance.now() - rowChange.at) / ROW_CHANGE) : 1;
        const grown = change * change * (3 - 2 * change);
        const meter = player.meter();
        const moving = Boolean(meter && state?.playing && !reducedMotion.matches);
        const key = `${width}x${height} ${played} ${from.toFixed(3)} ${span.toFixed(3)} ${waveVersion} ${loop?.start} ${loop?.end}`;
        if (!force && !rowChange && !moving && !waveMoved && key === drawnBars) return;
        drawnBars = key;
        waveMoved = moving;
        const before = rowChange?.rows;
        if (change >= 1) rowChange = null;
        if (canvas.width !== width || canvas.height !== height) {
            canvas.width = width;
            canvas.height = height;
        }
        const context = canvas.getContext("2d");
        context.clearRect(0, 0, width, height);
        const css = getComputedStyle(document.documentElement);
        const ink = css.getPropertyValue("--ink").trim(), muted = css.getPropertyValue("--muted").trim(), honey = css.getPropertyValue("--honey").trim();
        const looped = loop?.end != null ? [loop.start, loop.end] : null;
        if (looped) {
            const a = Math.max(0, xOf(looped[0]) * ratio), b = Math.min(width, xOf(looped[1]) * ratio);
            context.globalAlpha = 0.16;
            context.fillStyle = honey;
            if (b > a) context.fillRect(a, 0, b - a, height);
        }
        // The light at the playhead, brighter while the sound is loud, that flares and widens on each beat.
        if (moving) {
            const strength = (darkScheme.matches ? 0.2 : 0.13) * (0.6 * meter.level + 1.5 * meter.pulse);
            const reach = 5 + 3 * meter.pulse;
            context.fillStyle = honey;
            for (let d = -5 * reach; d < 5 * reach; d++) {
                context.globalAlpha = strength * Math.exp(-Math.abs(d + 0.5) / reach);
                context.fillRect(Math.round((head + d) * ratio), 0, Math.ceil(ratio), height);
            }
        }
        // The whole song in one waveform, or the instruments' waveforms sharing the height, 4 points apart. Right after
        // the instruments change, the new bars grow out of the old ones: with as many rows as before, each column
        // glides to its new height; with more or fewer rows, the old rows fade out under the new ones.
        const first = Math.floor(from / slot), last = Math.ceil((from + span) / slot);
        const paint = (list, opacity, old) => {
            const gap = list.length > 1 ? 4 * ratio : 0;
            const rowHeight = (height - gap * (list.length - 1)) / list.length;
            list.forEach((row, index) => {
                const top = index * (rowHeight + gap);
                for (let k = first; k < last; k++) {
                    const start = k * slot;
                    if (start >= duration) break;
                    const a = start / duration, b = (start + slot) / duration;
                    let bar = barHeight(row, a, b, rowHeight, ratio);
                    if (old) bar = barHeight(old[index], a, b, rowHeight, ratio) * (1 - grown) + bar * grown;
                    const middle = start + slot / 2;
                    const inLoop = looped && middle >= looped[0] && middle <= looped[1];
                    // How much a beat moves this column: the most at the playhead, fading over about 18 points behind it
                    // and a few ahead of it. The columns rise and fall together, so nothing travels along them.
                    const fromHead = head - xOf(middle);
                    const kick = moving && bar ? meter.pulse * Math.exp(-(fromHead >= 0 ? fromHead / 18 : -fromHead / 4)) : 0;
                    const shown = bar ? bar * (1 + 0.35 * kick) : 1.5 * ratio;
                    const alpha = !bar ? 0.18 : inLoop ? (k < played ? 1 : 0.6) : k < played ? 0.85 : looped ? 0.18 : 0.3;
                    const x = Math.round(((start - from) / span) * width), y = top + (rowHeight - shown) / 2;
                    context.fillStyle = inLoop ? honey : k < played ? ink : muted;
                    context.globalAlpha = opacity * Math.min(1, alpha + kick * 0.3);
                    context.fillRect(x, y, barWidth, shown);
                    if (kick > 0.01 && !inLoop) {
                        context.fillStyle = honey;
                        context.globalAlpha = opacity * Math.min(1, alpha + kick * 0.3) * Math.min(1, kick * 0.5);
                        context.fillRect(x, y, barWidth, shown);
                    }
                }
            });
        };
        const glides = before && before.length === rows.length;
        if (before && !glides) paint(before, 1 - grown, null);
        paint(rows, before && !glides ? grown : 1, glides ? before : null);
        context.globalAlpha = 1;
    }

    /** The height of a row's bar for the part of the song between `a` and `b` (shares of its length), or 0 for a moment
     * that wasn't heard yet or an instrument that is silent there. A bar shows the highest of the heights under it. */
    function barHeight(row, a, b, height, ratio) {
        const levels = row?.levels;
        if (!levels?.length) return 0;
        const from = Math.floor(a * levels.length), to = Math.min(levels.length, Math.max(from + 1, Math.floor(b * levels.length)));
        let level = 0;
        for (let j = from; j < to; j++) level = Math.max(level, levels[j]);
        return level > 0 ? Math.max(2 * ratio, level * height) : 0;
    }

    function drawEnds(width, xOf) {
        const loop = currentLoop();
        for (const end of ["start", "end"]) {
            const element = $(`end-${end}`);
            const time = loop ? (end === "start" ? loop.start : loop.end) : null;
            const x = time == null ? null : xOf(time);
            element.hidden = x == null || x < -2 || x > width + 2;
            if (element.hidden) continue;
            element.style.left = `${x}px`;
            element.classList.toggle("flip", end === "start" ? x < 24 : x > width - 24);
            element.classList.toggle("selected", pickedEnd === end);
        }
    }

    let moveTimer = 0;
    let moveSentAt = 0;
    /** Moves an end here at once, and on the Mac at most every 150 ms while a finger drags it, then where it stops. */
    function moveEnd(end, time, final) {
        const loop = currentLoop();
        if (!loop || (end === "end" && loop.end == null)) return;
        const seconds = clampEnd(loop, end, time);
        changeLoop({ ...loop, [end]: seconds });
        clearTimeout(moveTimer);
        const send = () => {
            moveSentAt = performance.now();
            api("/api/loop", { action: "move", which: end, seconds }).catch(() => {});
        };
        if (final || performance.now() - moveSentAt > 150) send();
        else moveTimer = setTimeout(send, 150);
    }

    function timeAt(clientX) {
        const box = $("wave").getBoundingClientRect();
        const { from, span } = viewRange();
        return Math.min(songDuration(), from + Math.min(1, Math.max(0, (clientX - box.left) / box.width)) * span);
    }

    // A tap moves the song there, and so does a slide, with the playhead under the finger until it lifts. Holding still
    // for a moment and then sliding makes a loop of the part that the finger covers. A drag on a tab moves that end,
    // and a tap on a tab picks it for the buttons beside play, and a second tap lets it go.
    let gesture = null;
    const HOLD_TO_LOOP = 400;
    function showSelection(from, to) {
        const box = $("wave").getBoundingClientRect();
        const a = Math.max(box.left, Math.min(from, to)), b = Math.min(box.right, Math.max(from, to));
        const selection = $("wave-selection");
        selection.hidden = false;
        selection.style.left = `${a - box.left}px`;
        selection.style.width = `${Math.max(2, b - a)}px`;
    }
    // Fingers on the waveform and on the strip of the whole song under a close-up, by touch identifier, or the mouse.
    // A phone's fingers come from touch events, whose list of touches is always whole. With pointer events, the waveform
    // on an iPhone missed the lift of a finger that left it during a pinch (WebKit bug 220196 is about the same capture),
    // and that finger stayed counted, so every later touch read as the second finger of a pinch.
    // Two fingers zoom the waveform in or out, and stop whatever the first finger was doing. The second finger counts
    // wherever it lands while the first is on the waveform, since a pinch rarely fits in the waveform's height.
    const fingers = new Map();
    let pinch = null;
    const fingerDistance = () => {
        const [a, b] = [...fingers.values()];
        return Math.max(24, Math.hypot(a.x - b.x, a.y - b.y));
    };
    const onStrip = (target) => Boolean(target?.closest?.("#zoom-map"));
    const onWave = (target) => Boolean(target?.closest?.("#wave, #zoom-map"));

    /** The moment of the song under `clientX` on the strip of the whole song. */
    function stripTimeAt(clientX) {
        const box = $("zoom-map").getBoundingClientRect();
        return songDuration() * Math.min(1, Math.max(0, (clientX - box.left) / Math.max(1, box.width)));
    }

    function fingerDown(id, x, y, target) {
        if (!songDuration()) return false;
        fingers.set(id, { x, y });
        if (fingers.size === 2) {
            if (gesture) {
                clearTimeout(gesture.hold);
                gesture = null;
                scrubTime = null;
                $("wave-selection").hidden = true;
            }
            frozenFrom = null;
            released = null;
            zoomAnimation = null;
            pinch = { distance: fingerDistance(), zoom };
            drawWave(true);
            return true;
        }
        if (fingers.size > 2 || pinch || !state?.seekable) return true;
        // The strip moves the song over its whole length, as the HUD's does, and the close-up follows.
        if (onStrip(target)) {
            gesture = { id, x, end: null, moved: false, mode: "strip", hold: 0 };
            scrubTime = stripTimeAt(x);
            tick();
            return true;
        }
        const end = target?.closest?.(".loop-end")?.dataset.end ?? null;
        if (currentZoom() > 1.001) frozenFrom = viewRange().from;
        gesture = { id, x, end, moved: false, mode: end ? "end" : "tap", hold: 0 };
        if (!end) {
            const mine = gesture;
            mine.hold = setTimeout(() => {
                if (gesture !== mine || mine.mode !== "tap") return;
                mine.mode = "select";
                showSelection(mine.x, mine.x);
            }, HOLD_TO_LOOP);
        }
        return true;
    }

    function fingerMove(id, x, y) {
        const finger = fingers.get(id);
        if (!finger) return;
        finger.x = x;
        finger.y = y;
        if (pinch) {
            if (fingers.size < 2) return;
            autoZoomed = false;
            return setZoom((pinch.zoom * fingerDistance()) / pinch.distance, false);
        }
        if (!gesture || id !== gesture.id) return;
        if (gesture.mode === "strip") {
            scrubTime = stripTimeAt(x);
            return tick();
        }
        if (!gesture.moved && Math.abs(x - gesture.x) < 6) return;
        gesture.moved = true;
        if (gesture.mode === "end") return moveEnd(gesture.end, timeAt(x), false);
        if (gesture.mode === "tap") {
            clearTimeout(gesture.hold);
            gesture.mode = "scrub";
        }
        if (gesture.mode === "select") return showSelection(gesture.x, x);
        scrubTime = timeAt(x);
        tick();
    }

    function fingerUp(id, x, cancelled) {
        if (!fingers.delete(id)) return;
        if (pinch) {
            if (fingers.size < 2) {
                pinch = null;
                // A pinch that barely zoomed shows the whole song.
                if (zoom < 1.1) setZoom(1, true);
            }
            return;
        }
        if (!gesture || id !== gesture.id) return;
        const { x: startX, end, moved, mode, hold } = gesture;
        gesture = null;
        clearTimeout(hold);
        if (frozenFrom != null) {
            released = { from: frozenFrom, at: performance.now() };
            frozenFrom = null;
        }
        scrubTime = null;
        $("wave-selection").hidden = true;
        if (cancelled) return drawWave(true);
        if (mode === "end") {
            if (moved) return moveEnd(end, timeAt(x), true);
            pickedEnd = pickedEnd === end ? null : end;
            return drawTransport();
        }
        if (mode === "select") {
            const a = timeAt(Math.min(startX, x)), b = timeAt(Math.max(startX, x));
            if (b - a < 0.25) return;
            pickedEnd = null;
            changeLoop({ start: a, end: b });
            zoomToLoop({ start: a, end: b });
            api("/api/loop", { action: "set", start: a, end: b }).catch((error) => failIcon($("loop-button"), error));
            return;
        }
        pickedEnd = null;
        const seconds = mode === "strip" ? stripTimeAt(x) : timeAt(x);
        state.position = seconds;
        stateAt = performance.now();
        drawTransport();
        transport({ action: "seek", seconds });
    }

    // A finger that the screen no longer has lifted where the page heard nothing of it.
    function forgetLifted(touches) {
        const down = new Set([...touches].map((touch) => touch.identifier));
        for (const [id, finger] of [...fingers]) if (id !== "mouse" && !down.has(id)) fingerUp(id, finger.x, true);
    }
    function touchStart(event) {
        forgetLifted(event.touches);
        let used = false;
        for (const touch of event.changedTouches) {
            if (fingers.has(touch.identifier) || (!onWave(touch.target) && fingers.size !== 1)) continue;
            used = fingerDown(touch.identifier, touch.clientX, touch.clientY, touch.target) || used;
        }
        if (used) event.preventDefault();
        followTouches(fingers.size > 0);
    }
    function touchMove(event) {
        let ours = false;
        for (const touch of event.changedTouches) {
            if (!fingers.has(touch.identifier)) continue;
            ours = true;
            fingerMove(touch.identifier, touch.clientX, touch.clientY);
        }
        if (ours) event.preventDefault();
    }
    function touchEnd(event) {
        for (const touch of event.changedTouches) fingerUp(touch.identifier, touch.clientX, event.type === "touchcancel");
        forgetLifted(event.touches);
        if (!fingers.size) followTouches(false);
    }
    // The whole page's touches are followed only while a finger is on the waveform, so that scrolling elsewhere never
    // waits for the page.
    let following = false;
    function followTouches(on) {
        if (on === following) return;
        following = on;
        const method = on ? "addEventListener" : "removeEventListener";
        document[method]("touchstart", touchStart, { capture: true, passive: false });
        document[method]("touchmove", touchMove, { capture: true, passive: false });
        document[method]("touchend", touchEnd, { capture: true });
        document[method]("touchcancel", touchEnd, { capture: true });
    }
    for (const element of [$("wave"), $("zoom-map")]) {
        element.addEventListener("touchstart", touchStart, { passive: false });
        // A mouse or a pen: one pointer, held by the element that it pressed.
        element.addEventListener("pointerdown", (event) => {
            if (event.pointerType === "touch" || event.button > 0) return;
            if (!fingerDown("mouse", event.clientX, event.clientY, event.target)) return;
            element.setPointerCapture(event.pointerId);
            event.preventDefault();
        });
        element.addEventListener("pointermove", (event) => { if (event.pointerType !== "touch") fingerMove("mouse", event.clientX, event.clientY); });
        element.addEventListener("pointerup", (event) => { if (event.pointerType !== "touch") fingerUp("mouse", event.clientX, false); });
        element.addEventListener("pointercancel", (event) => { if (event.pointerType !== "touch") fingerUp("mouse", event.clientX, true); });
    }
    addEventListener("resize", () => drawWave(true));

    /** A long press on the loop button loops the whole song, which repeats it. */
    function loopWholeSong() {
        const duration = songDuration();
        if (!duration) return;
        // A hair before the end, so that another player loops before it moves on to the next song.
        const end = Math.max(0.3, duration - 0.1);
        pickedEnd = null;
        changeLoop({ start: 0, end });
        api("/api/loop", { action: "set", start: 0, end }).catch((error) => failIcon($("loop-button"), error));
    }

    /** The loop spans the whole song, as a long press on the loop button or on the record makes it. */
    function wholeSongLooped(loop = currentLoop()) {
        const duration = songDuration();
        return Boolean(loop && loop.end != null && duration && loop.start <= 0.05 && loop.end >= duration - 0.35);
    }

    /** Repeat song, the web remote's way: a loop of the whole song, which the same long press stops again. */
    function toggleRepeat() {
        if (!state?.title || !songDuration() || !state.seekable) return;
        if (!wholeSongLooped()) return loopWholeSong();
        pickedEnd = null;
        changeLoop(null);
        if (autoZoomed) zoomOut();
        api("/api/loop", { action: "clear" }).catch((error) => failIcon($("loop-button"), error));
    }

    function loopButton() {
        const button = $("loop-button");
        let held = 0;
        let wholeSong = false;
        button.addEventListener("pointerdown", () => {
            if (button.disabled) return;
            wholeSong = false;
            clearTimeout(held);
            held = setTimeout(() => {
                wholeSong = true;
                navigator.vibrate?.(10);
                toggleRepeat();
            }, 500);
        });
        for (const name of ["pointerup", "pointercancel", "pointerleave"]) button.addEventListener(name, () => clearTimeout(held));
        button.addEventListener("contextmenu", (event) => event.preventDefault());
        button.addEventListener("click", () => {
            if (wholeSong) {
                wholeSong = false;
                return;
            }
            pressLoop();
        });
    }

    /** The loop button works as R does on the Mac: it starts the loop where the song is, ends it, then clears it. */
    function pressLoop() {
        const loop = currentLoop();
        const position = heardPosition() ?? 0;
        if (!loop) changeLoop({ start: position, end: null });
        else if (loop.end == null) {
            const ended = { ...loop, end: Math.max(position, loop.start + 0.25) };
            changeLoop(ended);
            zoomToLoop(ended);
        } else {
            pickedEnd = null;
            changeLoop(null);
            if (autoZoomed) zoomOut();
        }
        // The Mac is ahead of what the phone plays, so it is told by how much the press is behind it.
        const behind = output === "phone" && state?.playing ? player.lag() * (state.speed || 1) : 0;
        api("/api/loop", { action: "press", behind }).catch((error) => failIcon($("loop-button"), error));
    }

    /** The pair of buttons beside play, as the iPhone's Skip buttons setting picks it: "seconds" for 5 seconds back and
     * forward, "songs" for the previous and the next song. Kept on this phone. */
    const SKIP_KEY = "muskey:skip-buttons";
    function skipPair() {
        try {
            return localStorage.getItem(SKIP_KEY) === "songs" ? "songs" : "seconds";
        } catch {
            return "seconds";
        }
    }
    function setSkipPair(pair) {
        try {
            localStorage.setItem(SKIP_KEY, pair);
        } catch {}
        drawTransport();
        drawLoopControls();
        if (!$("settings").hidden) drawSettings();
    }

    /** When a swipe last flipped the pair, so that the tap that its lift may make doesn't skip. */
    let flippedAt = -Infinity;

    /** A swipe up or down on either button turns both over to the other pair, around their horizontal middle: a swipe
     * up turns their tops away, a swipe down turns them towards the eye, as on the iPhone. */
    function flipSkips(up) {
        flippedAt = performance.now();
        navigator.vibrate?.(10);
        const next = skipPair() === "songs" ? "seconds" : "songs";
        const buttons = [$("mac-back"), $("mac-forward")];
        if (matchMedia("(prefers-reduced-motion: reduce)").matches || !buttons[0].animate) return setSkipPair(next);
        const half = 150, away = up ? 90 : -90;
        const turns = buttons.map((button) => button.animate(
            [{ transform: "perspective(160px) rotateX(0deg)" }, { transform: `perspective(160px) rotateX(${away}deg)` }],
            { duration: half, easing: "cubic-bezier(0.4, 0, 1, 1)", fill: "forwards" },
        ));
        turns[0].finished.then(() => {
            setSkipPair(next);
            buttons.forEach((button, index) => {
                button.animate(
                    [{ transform: `perspective(160px) rotateX(${-away}deg)` }, { transform: "perspective(160px) rotateX(0deg)" }],
                    { duration: half * 1.4, easing: "cubic-bezier(0.2, 0.9, 0.3, 1)" },
                );
                turns[index].cancel();
            });
        }, () => setSkipPair(next));
    }

    /** The buttons beside play: 5 seconds back or forward, the previous or the next song, or while a tab is picked, its
     * end by 20 ms, again and again while the finger stays down. */
    function stepButton(id, direction) {
        const button = $(id);
        let delay = 0;
        let repeat = 0;
        // The finger that holds the button, and when it went down. Any release stops the nudges: on the button, after
        // it moved off the button, or one that the page never heard because the page went away.
        let finger = null;
        let since = 0;
        const stop = () => {
            clearTimeout(delay);
            clearInterval(repeat);
            delay = repeat = 0;
        };
        const release = (event) => {
            if (finger == null || (event?.pointerId != null && event.pointerId !== finger)) return;
            finger = null;
            stop();
            const loop = currentLoop();
            if (loop && pickedEnd) moveEnd(pickedEnd, pickedEnd === "start" ? loop.start : loop.end, true);
        };
        const nudge = () => {
            const loop = currentLoop();
            if (finger == null || !loop || !pickedEnd || performance.now() - since > 15000) return release();
            const time = pickedEnd === "start" ? loop.start : loop.end;
            moveEnd(pickedEnd, time + direction * 0.02, false);
        };
        // A finger that goes up or down far or fast enough flips the pair when it lifts, wherever it lifts.
        let swipe = null;
        button.addEventListener("pointerdown", (event) => {
            if (event.button > 0) return;
            swipe = pickedEnd ? null : { id: event.pointerId, x: event.clientX, y: event.clientY, at: event.timeStamp };
            if (!pickedEnd || button.classList.contains("off")) return;
            stop();
            finger = event.pointerId;
            since = performance.now();
            button.setPointerCapture?.(event.pointerId);
            nudge();
            delay = setTimeout(() => (repeat = setInterval(nudge, 60)), 400);
        });
        addEventListener("pointerup", (event) => {
            if (!swipe || event.pointerId !== swipe.id) return;
            const dx = event.clientX - swipe.x, dy = event.clientY - swipe.y;
            const fast = Math.abs(dy) / Math.max(1, event.timeStamp - swipe.at) > 0.4;
            swipe = null;
            if (Math.abs(dy) > Math.abs(dx) * 1.2 && (Math.abs(dy) > 22 || (fast && Math.abs(dy) > 10))) flipSkips(dy < 0);
        });
        addEventListener("pointercancel", () => (swipe = null));
        for (const name of ["pointerup", "pointercancel", "lostpointercapture"]) button.addEventListener(name, release);
        for (const name of ["pointerup", "pointercancel"]) addEventListener(name, release);
        for (const name of ["touchend", "touchcancel", "blur"]) addEventListener(name, () => release());
        document.addEventListener("visibilitychange", () => release());
        button.addEventListener("contextmenu", (event) => event.preventDefault());
        button.addEventListener("click", () => {
            if (pickedEnd || button.classList.contains("off") || performance.now() - flippedAt < 600) return;
            if (skipPair() === "seconds") return transport({ action: direction < 0 ? "back" : "forward" });
            // Next on the last song of Muskey Player's list does nothing, as on the record.
            if (!state?.title || (direction > 0 && state.hasNext === false)) return;
            navigator.vibrate?.(10);
            skipSong(direction > 0);
        });
    }

    // MARK: Output: the Mac, or this phone through a live stream of the Mac's output

    let output = "mac";

    /** WebCodecs decodes the compressed stream without a delay, and browsers offer it only on secure pages: HTTPS, or
     * this device's own address. Safari has `AudioDecoder` on a plain HTTP page as well, where it decodes nothing, so
     * the page asks the decoder, and a decoder that fails once makes the page ask for PCM from then on. */
    let webCodecs = window.isSecureContext && typeof AudioDecoder === "function";
    const decodesAAC = (async () => {
        try {
            if (!webCodecs) return false;
            return (await AudioDecoder.isConfigSupported({ codec: "mp4a.40.2", sampleRate: 48000, numberOfChannels: 2 })).supported === true;
        } catch {
            return false;
        }
    })();
    decodesAAC.then((supported) => {
        webCodecs = supported;
        if (!$("settings").hidden) drawSettings();
    });
    const STREAM_KEY = "muskey:stream";

    /** The stream picked in Settings: compressed by default where WebCodecs decodes it, uncompressed otherwise, since the
     * audio element plays the compressed stream seconds behind the Mac. */
    function streamChoice() {
        try {
            const picked = localStorage.getItem(STREAM_KEY);
            if (picked === "compressed" || picked === "uncompressed") return picked;
        } catch {}
        return webCodecs ? "compressed" : "uncompressed";
    }

    /** The output that was picked by hand in the output menu, kept for the next visits. Without one, a phone plays every
     * new song itself: a song of Recents or Files, a link, an upload, Play on a paused song, or the playing song that
     * the Now row opens. */
    const OUTPUT_KEY = "muskey:output";
    function pickedOutput() {
        try {
            return localStorage.getItem(OUTPUT_KEY);
        } catch {
            return null;
        }
    }
    function pickOutput(next) {
        try {
            localStorage.setItem(OUTPUT_KEY, next);
        } catch {}
        setOutput(next);
    }
    /** This page plays new songs on the phone: a touch screen, and Mac never picked by hand. */
    function phoneByDefault() {
        return pickedOutput() !== "mac" && matchMedia("(pointer: coarse)").matches;
    }
    /** Called first in a tap that starts a song, since iOS lets Web Audio start only inside one. */
    function preferPhone() {
        if (output !== "phone" && phoneByDefault()) setOutput("phone");
    }

    /** Plays /api/stream, read from one long request and scheduled about a quarter of a second ahead in an AudioContext,
     * which starts inside the tap, as iOS asks. The stream is AAC that WebCodecs decodes here, about 70 MB an hour, or
     * 16-bit stereo PCM, ten times that, in a browser without the decoder. */
    const player = (() => {
        let context = null;
        let gain = null;
        let abort = null;
        let playAt = 0;
        let generation = 0;
        /** After a pause tapped on the phone: what was scheduled fades out in 60 ms, and what still arrives from the Mac,
         * the end of its fade and the silence after it, is left out until a play. */
        let held = false;
        const sources = new Set();
        // What arrived since the last report, for the Mac's log: seconds of audio, their loudest sample, and the data.
        let receivedSeconds = 0;
        let receivedBytes = 0;
        let peak = 0;
        let format = "pcm";
        setInterval(() => {
            if (!context || abort === null) return;
            const db = peak > 0 ? Math.round(20 * Math.log10(peak)) : -Infinity;
            report(`stream: ${receivedSeconds.toFixed(1)} s received in 10 s as ${format} (${Math.round(receivedBytes / 1000)} kB), peak ${db} dB, ${Math.round((playAt - context.currentTime) * 1000)} ms ahead${leftOut ? `, ${leftOut.toFixed(2)} s left out` : ""}`, "debug");
            leftOut = 0;
            receivedSeconds = 0;
            receivedBytes = 0;
            peak = 0;
        }, 10000);

        let aacFailed = false;
        /** When the last bytes of the stream arrived, to notice a stream that stopped without an error. */
        let lastBytesAt = 0;

        // The meter of what the stream plays, for the waveform's motion, as the iPhone app measures its output. It reads
        // the sound before the volume, so the tests' muted stream still moves the waveform.
        let analyser = null;
        let samples = null;
        const metered = { at: 0, level: 0, average: 0, pulse: 0 };
        /** The readings of the last moments, by the context's time, since the output is heard later than it is read. */
        const readings = [];

        function ensureContext() {
            if (!context) {
                if (navigator.audioSession) navigator.audioSession.type = "playback";
                context = new AudioContext();
                gain = context.createGain();
                gain.gain.value = testMute ? 0 : 1;
                gain.connect(context.destination);
                analyser = context.createAnalyser();
                analyser.fftSize = 1024;
                samples = new Float32Array(analyser.fftSize);
                context.onstatechange = () => {
                    if (abort === null) return;
                    report(`stream: the audio is ${context.state}`, "info");
                    wake("the audio stopped");
                };
            }
            return context.resume();
        }

        /** iOS stops the page's audio when another app plays sound or the phone switches apps ("interrupted", or
         * "suspended"), and doesn't start it again, so the phone went quiet while the Mac played on. The page starts it
         * again as soon as iOS allows: when the audio changes state, when the page shows again, on any tap, and every
         * second until it runs. */
        function wake(reason) {
            if (abort === null && !element) return;
            if (element) {
                if (element.paused && !held) element.play().catch(() => {});
                return;
            }
            if (!context || context.state === "running" || context.state === "closed") return;
            context.resume().then(() => {
                // The clock stopped while the audio did, so the next frames are scheduled from now.
                playAt = 0;
                report(`stream: the audio runs again (${reason})`, "info");
            }).catch(() => {});
        }
        document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") wake("the page shows again"); });
        addEventListener("pageshow", () => wake("the page shows again"));
        addEventListener("focus", () => wake("the page has focus again"));
        addEventListener("pointerdown", () => wake("a tap"), true);
        setInterval(() => {
            wake("a second passed");
            // A stream that sent nothing for 4 seconds is connected again; iOS can end the request in the background
            // without an error, and the reader then waits forever.
            if (abort !== null && !element && lastBytesAt && performance.now() - lastBytesAt > 4000) {
                report("stream: nothing arrived for 4 s, connecting again", "info");
                lastBytesAt = 0;
                abort.abort();
            }
        }, 1000);

        async function run(mine) {
            // Failures in a row, which space the tries out up to 5 seconds while the Mac sleeps or is away.
            let failures = 0;
            while (mine === generation) {
                const request = new AbortController();
                abort = request;
                try {
                    const asked = !aacFailed && streamChoice() === "compressed" && (await decodesAAC);
                    const response = await fetch(asked ? "/api/stream?format=aac" : "/api/stream", { cache: "no-store", signal: request.signal });
                    if (!response.ok) throw new Error(`the stream answered ${response.status}`);
                    failures = 0;
                    // The Mac sends PCM when it can't encode AAC at its output's rate.
                    const aac = (response.headers.get("Content-Type") || "").startsWith("audio/aac");
                    const rate = Number(response.headers.get("X-Sample-Rate")) || 48000;
                    format = aac ? "aac" : "pcm";
                    report(`stream connected at ${rate} Hz as ${format}, the context runs at ${context.sampleRate} Hz (${context.state})`, "info");
                    const reader = response.body.getReader();
                    playAt = 0;
                    lastBytesAt = performance.now();
                    if (aac) {
                        await readAAC(reader, rate, mine);
                    } else {
                        let carry = new Uint8Array(0);
                        for (;;) {
                            const { value, done } = await reader.read();
                            if (done || mine !== generation) break;
                            receivedBytes += value.length;
                            lastBytesAt = performance.now();
                            const bytes = new Uint8Array(carry.length + value.length);
                            bytes.set(carry);
                            bytes.set(value, carry.length);
                            const usable = bytes.length - (bytes.length % 4);
                            carry = bytes.slice(usable);
                            schedule(new DataView(bytes.buffer, 0, usable), usable / 4, rate);
                        }
                    }
                } catch (error) {
                    if (mine !== generation) return;
                    if (failures++ === 0) report(`stream: ${error.message}`);
                }
                // A request that the page stopped reading, after a failed decoder, would still count as a listener.
                request.abort();
                // The Mac closes the stream when its output changes rate, and the page connects again at once.
                if (mine === generation) await new Promise((resolve) => setTimeout(resolve, Math.min(5000, 300 * 2 ** Math.min(failures, 5))));
            }
        }

        /** Splits the stream into its ADTS frames, which carry their length, and decodes them in order. */
        async function readAAC(reader, rate, mine) {
            let failed = null;
            const decoder = new AudioDecoder({
                output: (data) => {
                    try {
                        scheduleDecoded(data);
                    } finally {
                        data.close();
                    }
                },
                error: (error) => (failed = error),
            });
            decoder.configure({ codec: "mp4a.40.2", sampleRate: rate, numberOfChannels: 2 });
            let carry = new Uint8Array(0);
            let timestamp = 0;
            try {
                for (;;) {
                    const { value, done } = await reader.read();
                    if (done || mine !== generation) break;
                    if (failed) {
                        aacFailed = true;
                        throw new Error(`the AAC decoder failed (${failed.message}), switching to PCM`);
                    }
                    receivedBytes += value.length;
                    lastBytesAt = performance.now();
                    const bytes = new Uint8Array(carry.length + value.length);
                    bytes.set(carry);
                    bytes.set(value, carry.length);
                    let at = 0;
                    while (bytes.length - at >= 7) {
                        // A frame starts with 12 bits set; anything else is skipped until the next one.
                        if (bytes[at] !== 0xff || (bytes[at + 1] & 0xf0) !== 0xf0) {
                            at++;
                            continue;
                        }
                        const length = ((bytes[at + 3] & 0x03) << 11) | (bytes[at + 4] << 3) | (bytes[at + 5] >> 5);
                        if (length < 7) {
                            at++;
                            continue;
                        }
                        if (bytes.length - at < length) break;
                        decoder.decode(new EncodedAudioChunk({ type: "key", timestamp, data: bytes.slice(at, at + length) }));
                        timestamp += (1024 / rate) * 1e6;
                        at += length;
                    }
                    carry = bytes.slice(at);
                }
            } finally {
                if (decoder.state !== "closed") decoder.close();
            }
        }

        function scheduleDecoded(data) {
            const frames = data.numberOfFrames;
            if (!frames || !context) return;
            const buffer = context.createBuffer(2, frames, data.sampleRate);
            for (let channel = 0; channel < 2; channel++) {
                data.copyTo(buffer.getChannelData(channel), { planeIndex: Math.min(channel, data.numberOfChannels - 1), format: "f32-planar" });
            }
            let loudest = 0;
            for (const samples of [buffer.getChannelData(0), buffer.getChannelData(1)]) {
                for (let i = 0; i < frames; i++) loudest = Math.max(loudest, Math.abs(samples[i]));
            }
            queue(buffer, loudest);
        }

        function schedule(view, frames, rate) {
            if (!frames || !context) return;
            const buffer = context.createBuffer(2, frames, rate);
            const left = buffer.getChannelData(0);
            const right = buffer.getChannelData(1);
            let loudest = 0;
            for (let i = 0; i < frames; i++) {
                left[i] = view.getInt16(i * 4, true) / 32768;
                right[i] = view.getInt16(i * 4 + 2, true) / 32768;
                loudest = Math.max(loudest, Math.abs(left[i]), Math.abs(right[i]));
            }
            queue(buffer, loudest);
        }

        /** Audio was left out and the sound is faded out up to `playAt`. */
        let cut = false;
        /** Seconds of audio left out since the last report. */
        let leftOut = 0;
        function queue(buffer, loudest) {
            receivedSeconds += buffer.duration;
            peak = Math.max(peak, loudest);
            if (held) return;
            const now = context.currentTime;
            // Too close to the speaker after a gap: start again a quarter second ahead. Too far ahead after a burst, like
            // the first frames out of the AAC decoder or a stall on Wi-Fi: leave this part out, so that the phone stays
            // close to the Mac. Moving playAt back instead would play two parts over each other.
            if (playAt < now + 0.03) {
                playAt = now + 0.25;
                if (cut) {
                    // The fade out before the part left out has played, and nothing after it faded back in.
                    cut = false;
                    gain.gain.cancelScheduledValues(now);
                    gain.gain.setValueAtTime(testMute ? 0 : 1, now);
                }
            } else if (playAt > now + (cut ? 0.28 : 0.45)) {
                // The sound fades out over the last 8 ms before the part left out and back in after it, since a
                // waveform cut in the middle clicks. Once audio is left out, it is left out until the phone is back
                // near a quarter second: stopping right under the limit would cut again at every late packet.
                if (!cut) {
                    cut = true;
                    if (!testMute) {
                        gain.gain.setValueAtTime(1, playAt - 0.008);
                        gain.gain.linearRampToValueAtTime(0, playAt);
                    }
                }
                leftOut += buffer.duration;
                return;
            }
            if (cut) {
                cut = false;
                if (!testMute) {
                    gain.gain.setValueAtTime(0, playAt);
                    gain.gain.linearRampToValueAtTime(1, playAt + 0.008);
                }
            }
            const source = context.createBufferSource();
            source.buffer = buffer;
            source.connect(gain);
            source.connect(analyser);
            source.start(playAt);
            sources.add(source);
            source.onended = () => sources.delete(source);
            playAt += buffer.duration;
        }

        /** The compressed stream without WebCodecs: the browser's audio element plays it, a few seconds behind the Mac,
         * since it buffers a compressed stream before it starts. iOS lets an element play only after a tap played it,
         * so the tap of an upload primes one for the stream that starts once the file is picked. */
        let element = null;
        let primed = null;
        let elementAt = 0;
        /** Seconds from asking for the stream to hearing it, which is how far the element plays behind the Mac. */
        let elementDelay = 0;
        /** The element failed twice in a row, as it does at an output rate that the Mac can't compress: PCM from then on. */
        let elementFailed = false;
        let elementFailures = 0;
        const elementMode = () => streamChoice() === "compressed" && !webCodecs && !elementFailed;

        function startElement(mine) {
            element = primed ?? new Audio();
            primed = null;
            element.muted = testMute;
            element.src = `/api/stream?format=aac&element=1&t=${Date.now()}`;
            elementAt = performance.now();
            format = "aac in the audio element";
            const started = element;
            started.addEventListener("playing", () => {
                if (mine !== generation) return;
                elementFailures = 0;
                elementDelay = (performance.now() - elementAt) / 1000 - started.currentTime;
                report(`stream: the audio element plays, ${elementDelay.toFixed(1)} s after it asked`, "info");
            }, { once: true });
            // The Mac ends the stream when its output changes rate, and a network that dropped ends it with an error. An
            // element starts neither again, so the page gives it the stream once more.
            const again = (why) => {
                if (mine !== generation || element !== started) return;
                if (++elementFailures >= 2) {
                    report(`stream: the audio element ${why} again, switching to PCM`, "info");
                    elementFailed = true;
                    started.pause();
                    started.removeAttribute("src");
                    element = null;
                    ensureContext().catch(() => {});
                    return run(mine);
                }
                report(`stream: the audio element ${why}, connecting again`, "info");
                setTimeout(() => {
                    if (mine !== generation || element !== started) return;
                    started.src = `/api/stream?format=aac&element=1&t=${Date.now()}`;
                    elementAt = performance.now();
                    started.play().catch(() => {});
                }, 1000);
            };
            started.addEventListener("error", () => again(`failed (${started.error?.code ?? "unknown"})`));
            started.addEventListener("ended", () => again("reached the end of the stream"));
            return started.play();
        }

        return {
            /** Called from the tap on Phone. */
            start() {
                const mine = ++generation;
                if (elementMode()) return startElement(mine);
                const resumed = ensureContext();
                run(mine);
                return resumed;
            },
            /** Called from a tap that may start the stream later, outside of it. */
            unlock() {
                if (!elementMode()) return ensureContext().catch(() => {});
                primed = primed ?? new Audio();
                primed.play().catch(() => {});
            },
            /** The stream that `unlock` prepared for never started. */
            relock() {
                if (abort === null && !element) context?.suspend();
            },
            stop() {
                generation++;
                abort?.abort();
                abort = null;
                lastBytesAt = 0;
                context?.suspend();
                if (element) {
                    element.pause();
                    element.removeAttribute("src");
                    element.load();
                    element = null;
                }
            },
            hold() {
                if (held) return;
                held = true;
                if (element) element.muted = true;
                if (!context || !gain) return;
                const now = context.currentTime;
                gain.gain.cancelScheduledValues(now);
                gain.gain.setValueAtTime(gain.gain.value, now);
                gain.gain.linearRampToValueAtTime(0, now + 0.06);
                for (const source of sources) {
                    try {
                        source.stop(now + 0.07);
                    } catch {}
                }
                sources.clear();
                playAt = 0;
                cut = false;
            },
            release() {
                if (!held) return;
                held = false;
                if (element) element.muted = testMute;
                if (!context || !gain) return;
                const now = context.currentTime;
                gain.gain.cancelScheduledValues(now);
                gain.gain.setValueAtTime(testMute ? 0 : 1, now);
            },
            /**
             * How loud the stream plays at the moment that is heard, read once a frame: `level` from 0 (−48 dBFS or
             * quieter) to 1, and `pulse` from 0 to 1, which jumps on a beat or a hit by how much louder it is than the
             * last half second, then falls to a third every 120 ms. Null while the stream doesn't play here, and with
             * the audio element, whose sound the page can't read.
             */
            meter() {
                if (!analyser || element || held || abort === null || context.state !== "running") {
                    metered.at = 0;
                    readings.length = 0;
                    return null;
                }
                const now = context.currentTime;
                const first = !metered.at;
                const seconds = first ? 0 : Math.min(0.1, Math.max(0, now - metered.at));
                metered.at = now;
                analyser.getFloatTimeDomainData(samples);
                let sum = 0;
                for (const sample of samples) sum += sample * sample;
                const rms = Math.sqrt(sum / samples.length);
                metered.level = rms > metered.level ? rms : metered.level * Math.exp(-seconds / 0.25);
                // A beat stands out from the sound around it: the rise over the average of the last half second or so,
                // which a long loud part catches up with. Near silence, noise would count, so it doesn't.
                metered.average = first ? rms : metered.average + (rms - metered.average) * (1 - Math.exp(-seconds / 0.6));
                const rise = rms > 0.003 && metered.average > 1e-5 ? 20 * Math.log10(rms / metered.average) : 0;
                const hit = Math.min(1, Math.max(0, (rise - 1) / 5));
                metered.pulse = Math.max(hit, metered.pulse * Math.exp(-seconds / 0.12));
                const level = metered.level > 0 ? Math.min(1, Math.max(0, (20 * Math.log10(metered.level) + 48) / 48)) : 0;
                readings.push({ at: now, level, pulse: metered.pulse });
                // What the page reads now is heard after the output's latency, a quarter of a second over Bluetooth.
                const heard = now - (context.outputLatency || 0);
                while (readings.length > 1 && readings[1].at <= heard) readings.shift();
                return readings[0];
            },
            /** Seconds between the Mac playing a moment and this phone playing it. */
            lag() {
                // The element's clock tells when it fell further behind. A muted element in the iOS simulator never
                // moves it (an unmuted one does), so the delay at the start stands in until the clock moves.
                if (element) return element.currentTime > 0.5 ? Math.max(0, (performance.now() - elementAt) / 1000 - element.currentTime) : elementDelay;
                // The encoder on the Mac holds back about 60 ms of AAC.
                // Headphones over Bluetooth play later still, by what the browser reports for its output.
                return context && playAt ? Math.max(0, playAt - context.currentTime) + (format === "aac" ? 0.11 : 0.05) + (context.outputLatency || 0) : 0;
            },
        };
    })();

    function setOutput(next) {
        if (next === output) return;
        output = next;
        clearFailures();
        if (output === "phone") {
            // Inside the tap: iOS lets Web Audio start only from one.
            player.start().catch((error) => {
                report(`audio refused: ${error.name} ${error.message}`);
                player.stop();
                output = "mac";
                drawOutput();
                failIcon($("output-button"), new Error("This phone refused to play the sound. Tap the output button to try again"));
            });
        } else {
            player.stop();
            // The Mac plays out loud again at once, instead of waiting to see whether the stream comes back.
            api("/api/leave", {}).catch(() => {});
        }
        drawOutput();
        setTimeout(refreshState, 400);
    }

    function drawOutput() {
        $("out-mac").setAttribute("aria-checked", String(output === "mac"));
        $("out-phone").setAttribute("aria-checked", String(output === "phone"));
        $("output-icon").style.setProperty("--symbol", symbol(output === "phone" ? "iphone" : "macbook"));
        $("output-button").classList.toggle("phone", output === "phone");
        $("output-button").setAttribute("aria-label", output === "phone" ? "Output: this phone" : "Output: Mac");
    }

    function showOutputMenu(shown) {
        $("output-menu").hidden = !shown;
        $("output-button").setAttribute("aria-expanded", String(shown));
    }

    // MARK: Save

    /** Save and Transcribe take the loop once it has an end, and the whole song otherwise. */
    /** What a save would write: the key, the tempo, the instruments and the loop. */
    function saveSettings() {
        const loop = currentLoop();
        return JSON.stringify([shift, speed, [...muted].sort(), loop?.end != null ? [loop.start, loop.end] : null]);
    }
    /** The song that the last save wrote, which Share offers until the key, tempo, instruments or loop change. */
    let shared = null;

    /** Share in the top row writes the song as it plays, or its loop, and then shares the file that it wrote. */
    function drawSaveAndNotes() {
        const looped = currentLoop()?.end != null;
        const save = $("save");
        const busy = save.classList.contains("failed") || save.classList.contains("working");
        if (shared && shared.settings !== saveSettings()) shared = null;
        save.hidden = !state?.song;
        save.classList.toggle("ready", Boolean(shared));
        if (!busy) save.setAttribute("aria-label", shared ? "Share" : looped ? "Save loop" : "Save song");
        drawTranscribeLabel();
    }

    /** The song as it plays on the Mac, with its key, tempo and instruments, or only its loop, written on the Mac
     * and then shared from the phone, or downloaded where the browser can't share files. */
    async function save() {
        const button = $("save");
        if (!state?.song || button.classList.contains("working")) return;
        if (shared) return share(shared);
        clearFailures();
        const loop = currentLoop();
        const body = {
            song: state.song,
            format: "m4a",
            key: signed(shift),
            speed,
            stems: muted.size ? STEMS.map((s) => s.name).filter((n) => !muted.has(n)) : undefined,
            ...(loop?.end != null ? { from: loop.start, to: loop.end } : {}),
        };
        try {
            const settings = saveSettings();
            const job = await follow(await api("/api/write", body), button);
            // The file is fetched now, because sharing it has to happen inside the next tap.
            let file = null;
            try {
                const response = await fetch(job.file);
                const name = /filename\*=UTF-8''([^;]+)/.exec(response.headers.get("Content-Disposition") || "")?.[1];
                const blob = await response.blob();
                file = new File([blob], name ? decodeURIComponent(name) : "Song.m4a", { type: blob.type || "audio/mp4" });
            } catch (error) {
                report(`share: ${error.message}`);
            }
            shared = { settings, url: job.file, file };
            drawSaveAndNotes();
        } catch (error) {
            if (error.message !== "Stopped") fail(button, $("save-error"), error);
        }
    }

    function share({ url, file }) {
        if (file && navigator.canShare?.({ files: [file] })) {
            navigator.share({ files: [file] }).catch((error) => {
                if (error.name !== "AbortError" && error.name !== "NotAllowedError") report(`share: ${error.name} ${error.message}`);
            });
            return;
        }
        const link = document.createElement("a");
        link.href = url;
        link.download = file?.name || "";
        link.click();
    }

    // MARK: Notes

    /** The instrument that Transcribe writes: the only one that plays, since its stem is already separated. While
     * several play, Muskey picks the one with the most notes. Drums have no notes. */
    function notesTarget() {
        const playing = STEMS.filter((s) => !muted.has(s.name));
        return playing.length === 1 && playing[0].name !== "drums" ? playing[0] : null;
    }

    /** Transcribe names the instrument that plays alone, and the loop once it has an end. */
    function drawTranscribeLabel() {
        const button = $("transcribe");
        const target = notesTarget();
        const art = target && (target.name === "guitar" || target.name === "bass") ? "tab" : "staff";
        if (button.dataset.art !== art) {
            button.dataset.art = art;
            drawTranscribeArt();
        }
        // Transcribe needs one instrument playing alone. While several play, the button waits for a long press on one,
        // since Muskey would otherwise pick the instrument with the most notes by itself.
        const working = button.classList.contains("working");
        button.disabled = !target && !working;
        if (working) {
            $("transcribe-sub").textContent = "tap to stop";
            $("transcribe-sub").hidden = false;
            return;
        }
        if (button.classList.contains("failed")) return;
        const looped = currentLoop()?.end != null;
        const what = target ? `Transcribe ${target.label.toLowerCase()}` : "Transcribe";
        const label = looped ? (target ? `${what} in loop` : "Transcribe loop") : what;
        if ($("transcribe-label").textContent !== label) $("transcribe-label").textContent = label;
        $("transcribe-sub").textContent = "long press an instrument to transcribe";
        $("transcribe-sub").hidden = Boolean(target);
    }

    // The made-up notes on the button: a staff for most instruments and a tab for guitar and bass. They light up
    // with the notes window's glow as the transcription passes them.
    const ART_NOTES = (() => {
        let seed = 7;
        const next = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
        return Array.from({ length: 30 }, (_, i) => ({ x: (i + 0.5 + (next() - 0.5) * 0.4) / 30, place: Math.floor(next() * 9), string: Math.floor(next() * 6), fret: Math.floor(next() * 13) }));
    })();
    const art = { shown: 0, passed: new Map(), running: false };

    function drawTranscribeArt() {
        const canvas = $("transcribe-art");
        const button = $("transcribe");
        const width = canvas.clientWidth, height = canvas.clientHeight;
        if (!width || !height) return;
        const scale = devicePixelRatio || 1;
        if (canvas.width !== Math.round(width * scale) || canvas.height !== Math.round(height * scale)) {
            canvas.width = Math.round(width * scale);
            canvas.height = Math.round(height * scale);
        }
        const ctx = canvas.getContext("2d");
        ctx.setTransform(scale, 0, 0, scale, 0, 0);
        ctx.clearRect(0, 0, width, height);
        const dark = matchMedia("(prefers-color-scheme: dark)").matches;
        const working = button.classList.contains("working");
        // Without a share of the work done, a light sweeps across the notes again and again.
        const unknown = working && (button.classList.contains("unknown") || !(parseFloat(button.style.getPropertyValue("--done")) > 0));
        const sweep = (performance.now() % 2600) / 2600;
        const ink = dark ? "255 247 245" : "33 20 26";
        const theme = dark
            ? { accent: [0.76, 0.18, 62], hot: [0.86, 0.18, 76], glow: "oklch(0.78 0.19 60" }
            : { accent: [0.58, 0.24, 16], hot: [0.6, 0.26, 20], glow: "oklch(0.7 0.2 16" };
        const edge = 18;
        const done = working ? edge + art.shown * (width - 2 * edge) : -1;
        const tint = dark ? "oklch(0.66 0.13 74 / 0.2)" : "oklch(0.74 0.13 74 / 0.2)";
        if (unknown) {
            const x = edge + sweep * (width - 2 * edge);
            const band = ctx.createLinearGradient(x - 90, 0, x, 0);
            band.addColorStop(0, "transparent");
            band.addColorStop(1, tint);
            ctx.fillStyle = band;
            ctx.fillRect(x - 90, 0, 90, height);
        } else if (working) {
            ctx.fillStyle = tint;
            ctx.fillRect(0, 0, done, height);
        }
        const tab = button.dataset.art === "tab";
        const lines = tab ? 6 : 5;
        const gap = Math.min(tab ? 7 : 8, (height - 14) / (lines - 1));
        const top = (height - gap * (lines - 1)) / 2;
        ctx.strokeStyle = `rgb(${ink} / 0.12)`;
        ctx.lineWidth = 1;
        for (let line = 0; line < lines; line++) {
            ctx.beginPath();
            ctx.moveTo(edge, Math.round(top + line * gap) + 0.5);
            ctx.lineTo(width - edge, Math.round(top + line * gap) + 0.5);
            ctx.stroke();
        }
        const now = performance.now();
        let flashing = false;
        ctx.font = `700 ${Math.round(gap * 1.35)}px ui-rounded, system-ui, sans-serif`;
        ctx.textAlign = "center";
        ctx.textBaseline = "middle";
        /** A glow around a note or number that the transcription passed: strong as it lights, then fading to a faint
         * ember that stays while the button works. */
        const ember = (reached, flash) => {
            if (!reached) return;
            const strength = Math.min(1, (unknown ? 0 : 0.2) + flash * 0.8);
            if (strength < 0.02) return;
            ctx.shadowColor = `${theme.glow} / ${((dark ? 0.75 : 0.55) * strength).toFixed(3)})`;
            ctx.shadowBlur = gap * (0.6 + 1.6 * strength);
        };
        ART_NOTES.forEach((note, index) => {
            const x = edge + 6 + note.x * (width - 2 * edge - 12);
            let color = `rgb(${ink} / 0.2)`;
            let flash = 0;
            const reached = unknown || (working && x <= done);
            if (reached) {
                if (!art.passed.has(index)) art.passed.set(index, now);
                // A sweep lights each note when it passes it, and the note fades until the next sweep.
                const age = unknown ? ((sweep - (x - edge) / (width - 2 * edge) + 1) % 1) * 2.6 : (now - art.passed.get(index)) / 1000;
                flash = Math.min(1.35, Math.exp(-age / 0.7) * (1 + 0.45 * Math.exp(-age / 0.09)));
                if (flash > 0.02) flashing = true;
                const [l, c, h] = theme.accent.map((value, i) => value + (theme.hot[i] - value) * Math.min(1, flash) * (dark ? 0.75 : 0.5));
                color = `oklch(${l} ${c} ${h} / ${unknown ? Math.min(1, 0.2 + flash) : 1})`;
            }
            const y = tab ? top + note.string * gap : top + gap * 4 - note.place * (gap / 2);
            if (flash > 0.02) {
                const radius = gap * 2.4;
                const gradient = ctx.createRadialGradient(x, y, 0, x, y, radius);
                const alpha = (dark ? 0.34 : 0.3) * flash;
                gradient.addColorStop(0, `${theme.glow} / ${Math.min(1, alpha * 1.8)})`);
                gradient.addColorStop(0.3, `${theme.glow} / ${alpha * 0.7})`);
                gradient.addColorStop(1, `${theme.glow} / 0)`);
                ctx.save();
                if (dark) ctx.globalCompositeOperation = "lighter";
                ctx.fillStyle = gradient;
                ctx.fillRect(x - radius, y - radius, radius * 2, radius * 2);
                ctx.restore();
            }
            if (tab) {
                const text = String(note.fret);
                const half = ctx.measureText(text).width / 2 + 1.5;
                ctx.save();
                ctx.globalCompositeOperation = "destination-out";
                ctx.fillRect(x - half, y - gap * 0.45, half * 2, gap * 0.9);
                ctx.restore();
                ctx.save();
                ember(reached, flash);
                ctx.fillStyle = color;
                ctx.fillText(text, x, y + 0.5);
                ctx.restore();
            } else {
                ctx.save();
                ember(reached, flash);
                ctx.fillStyle = color;
                ctx.strokeStyle = color;
                ctx.beginPath();
                ctx.ellipse(x, y, gap * 0.62, gap * 0.44, -0.35, 0, Math.PI * 2);
                ctx.fill();
                ctx.lineWidth = 1.2;
                ctx.beginPath();
                ctx.moveTo(x + gap * 0.56, y - 0.5);
                ctx.lineTo(x + gap * 0.56, y - gap * 2.6);
                ctx.stroke();
                ctx.restore();
            }
        });
        return working || flashing;
    }

    /** Moves the light across the button towards the job's progress, and lets the last notes fade after it ends. */
    function animateArt() {
        if (art.running) return;
        art.running = true;
        const step = () => {
            const button = $("transcribe");
            const target = parseFloat(button.style.getPropertyValue("--done")) / 100 || 0;
            art.shown += (target - art.shown) * 0.08;
            if (button.classList.contains("working")) {
                $("transcribe-label").textContent = target > 0 ? `${Math.round(art.shown * 100)}%` : button.dataset.transcribing;
            }
            if (drawTranscribeArt()) return requestAnimationFrame(step);
            art.running = false;
        };
        requestAnimationFrame(step);
    }

    /** The transcription that runs on the Mac, which a tap on the working button stops. */
    let notesJob = null;
    /** Counts the transcriptions started and stopped, so a run that was stopped leaves the button to the next one. */
    let notesRun = 0;

    function stopTranscribing() {
        const button = $("transcribe");
        notesRun++;
        if (notesJob) api(`/api/cancel/${notesJob}`, {}).catch(() => {});
        notesJob = null;
        // The job's follower stops at its next check, and the button is back at once.
        button.token = null;
        progress(button, null);
        if (button.dataset.label) $("transcribe-label").textContent = button.dataset.label;
        delete button.dataset.label;
        drawTranscribeLabel();
        drawTranscribeArt();
    }

    async function transcribe() {
        const button = $("transcribe");
        if (button.classList.contains("working")) return stopTranscribing();
        if (button.classList.contains("failed")) clearFailures();
        const target = notesTarget();
        if (!state?.song || !target) return;
        button.dataset.label = $("transcribe-label").textContent;
        button.dataset.transcribing = `Transcribing ${target.label.toLowerCase()}`;
        art.shown = 0;
        art.passed.clear();
        const run = ++notesRun;
        button.classList.add("working");
        drawTranscribeLabel();
        animateArt();
        try {
            const loop = currentLoop();
            const part = loop?.end != null ? { from: loop.start, to: loop.end } : {};
            const started = await api("/api/write", { song: state.song, notes: target.name, format: "json", ...part });
            // Stopped before the Mac answered: the job that it started is stopped too.
            if (run !== notesRun) {
                api(`/api/cancel/${started.job}`, {}).catch(() => {});
                throw new Error("Stopped");
            }
            notesJob = started.job;
            const job = await follow(started, button);
            const data = await fetch(job.file).then((response) => response.json()).catch(() => {
                throw new Error(UNREACHABLE);
            });
            closeSheet();
            $("sheet").hidden = false;
            showSheet(true);
            setDock(0);
            sheet = MuskeySheet.mount($("sheet"), data, {
                shift,
                relative,
                onSeek: (time) => {
                    if (state?.seekable) transport({ action: "seek", seconds: Math.max(0, time) });
                },
                onChange: (next) => {
                    if (next.shift !== shift || next.relative !== relative) setKey(next.shift, next.relative);
                },
            });
            drawTransport();
        } catch (error) {
            if (error.message !== "Stopped") fail(button, $("notes-error"), error);
        } finally {
            // A stop already put the button back, and a transcription started after it keeps the button.
            if (run === notesRun) {
                notesJob = null;
                if (!button.classList.contains("failed")) delete button.dataset.label;
                drawTranscribeLabel();
                drawTranscribeArt();
            }
        }
    }

    /** The notes take the record's place, and Back closes them. */
    function showSheet(on) {
        $("stage").classList.toggle("notes", on);
        $("close").setAttribute("aria-label", on ? "Close notes" : "Close song");
    }

    function closeSheet() {
        sheet?.destroy();
        sheet = null;
        $("sheet").replaceChildren();
        $("sheet").hidden = true;
        showSheet(false);
    }

    // MARK: Dock

    /** How far the dock is open, from 0 for the floating transport to 1 for the sheet of tempo, instruments and notes. */
    let dockOpen = 0;
    /** The dock's state when it last came to rest, so a drag that crosses the middle doesn't count as an opening. */
    let dockSettledOpen = false;

    /** The wide Transcribe button shows the first three times the dock opens on this phone, and a pill beside
     * Instruments does after that, as on the iPhone. The pill opens the wide button until the dock opens again. */
    const TRANSCRIBE_SEEN_KEY = "muskey:transcribe-seen";
    let transcribePill = false;
    function dockOpened() {
        let seen = 0;
        try {
            seen = Number(localStorage.getItem(TRANSCRIBE_SEEN_KEY)) || 0;
            if (seen < 3) localStorage.setItem(TRANSCRIBE_SEEN_KEY, String(seen + 1));
        } catch {}
        transcribePill = seen >= 3;
        drawTranscribePill();
    }
    /** The notes need the song's file, which links and files have, and other players' songs don't. Without one,
     * neither the wide button nor the pill shows. */
    function drawTranscribePill() {
        const button = $("transcribe");
        const notes = Boolean(state?.song);
        const wide = !transcribePill || button.classList.contains("working") || button.classList.contains("failed");
        // The separation's progress needs the header's room while it runs, and Transcribe waits for it anyway.
        const separating = !$("separating").hidden;
        const parts = [button, $("notes-section"), $("transcribe-pill")];
        const hidden = [!wide, !notes || (!wide && $("notes-error").hidden), !notes || wide || separating];
        if (parts.every((part, index) => part.hidden === hidden[index])) return;
        if (notes && wide && button.hidden) requestAnimationFrame(drawTranscribeArt);
        parts.forEach((part, index) => { part.hidden = hidden[index]; });
        // The open dock is as tall as what it holds, and the wide button changes that.
        if (dockOpen > 0) $("song").style.setProperty("--more-h", `${moreRoom()}px`);
    }

    function setDock(value, animate = true) {
        dockOpen = Math.max(0, Math.min(1, value));
        // A drag moves the dock without animation and settles with it. A song that opens closes the dock at once.
        if (animate || dockOpen === 0) {
            const open = dockOpen > 0.5;
            if (open && !dockSettledOpen) dockOpened();
            dockSettledOpen = open;
        }
        const song = $("song");
        song.classList.toggle("dragging", !animate);
        song.style.setProperty("--more-h", `${moreRoom()}px`);
        song.style.setProperty("--open", dockOpen.toFixed(3));
        song.classList.toggle("dock-open", dockOpen > 0.5);
        $("handle").setAttribute("aria-expanded", String(dockOpen > 0.5));
        $("more").inert = dockOpen < 0.5;
        if (dockOpen > 0) requestAnimationFrame(drawTranscribeArt);
    }

    /** The sheet's height: all of it, or the room between the top row and the transport, where it then scrolls. */
    function moreRoom() {
        const natural = $("more-in").scrollHeight;
        const top = $("top").getBoundingClientRect().bottom;
        // The waveform grows to the height of three lanes as the dock opens.
        const wave = $("wave");
        const closed = $("dock").offsetHeight - $("more").offsetHeight + (wave.offsetParent ? 124 - wave.offsetHeight : 0);
        return Math.max(160, Math.min(natural, innerHeight - top - closed - 12));
    }

    /** The room that the closed dock takes at the bottom of the screen, which the record stays above. */
    function measureDock() {
        if (!open || dockOpen > 0) return;
        const song = $("song");
        // While the dock slides closed, it is still taller than when closed. Measured then, it padded the record by the
        // height of the half closed dock, and the record shrank and grew back as the dock closed. The end of the slide
        // measures it again.
        if (parseFloat(getComputedStyle(song).getPropertyValue("--open")) > 0.001) return;
        // The dock floats above the bottom edge, so the room it takes runs from its top to the bottom of the view.
        const room = song.getBoundingClientRect().bottom - $("dock").getBoundingClientRect().top;
        song.style.setProperty("--dock-room", `${Math.ceil(room)}px`);
    }

    /** The handle opens the dock with a tap, or follows a finger and settles open or closed. The handle spans the top of
     * the dock, and the room around the clocks and the buttons drags the dock too, as on the iPhone, where a tap does
     * nothing. */
    function dockHandle() {
        const handle = $("handle");
        let drag = null;
        const begin = (element, event, taps) => {
            element.setPointerCapture(event.pointerId);
            drag = { id: event.pointerId, taps, y: event.clientY, open: dockOpen, moved: false, height: moreRoom(), last: event.clientY, at: event.timeStamp, velocity: 0 };
        };
        const move = (event) => {
            if (!drag || event.pointerId !== drag.id) return;
            const travel = drag.y - event.clientY;
            if (!drag.moved && Math.abs(travel) < (drag.taps ? 4 : 8)) return;
            drag.moved = true;
            const elapsed = event.timeStamp - drag.at;
            if (elapsed > 0) drag.velocity = (drag.last - event.clientY) / elapsed;
            drag.last = event.clientY;
            drag.at = event.timeStamp;
            setDock(drag.open + travel / drag.height, false);
        };
        const end = (event) => {
            if (!drag || event.pointerId !== drag.id) return;
            const { moved, velocity, taps } = drag;
            drag = null;
            if (!moved) return taps && setDock(dockOpen > 0.5 ? 0 : 1);
            const target = Math.abs(velocity) > 0.4 ? (velocity > 0 ? 1 : 0) : dockOpen > 0.5 ? 1 : 0;
            requestAnimationFrame(() => setDock(target));
        };
        handle.addEventListener("pointerdown", (event) => {
            if (event.button > 0) return;
            begin(handle, event, true);
        });
        for (const zone of [$("transport").querySelector(".clocks"), $("transport").querySelector(".transport-buttons")]) {
            zone.addEventListener("pointerdown", (event) => {
                if (event.button > 0 || event.target.closest("button")) return;
                begin(zone, event, false);
            });
            zone.addEventListener("pointermove", move);
            zone.addEventListener("pointerup", end);
            zone.addEventListener("pointercancel", end);
        }
        handle.addEventListener("pointermove", move);
        handle.addEventListener("pointerup", end);
        handle.addEventListener("pointercancel", end);
        // A click from the keyboard has no pointer before it.
        handle.addEventListener("click", (event) => {
            if (event.detail === 0) setDock(dockOpen > 0.5 ? 0 : 1);
        });
        $("scrim").addEventListener("click", () => setDock(0));
    }

    // MARK: Open

    /** A link of Spotify or of any site that yt-dlp reads plays on the Mac. A playlist or an album plays all its songs. */
    async function playLink(event) {
        event.preventDefault();
        const button = $("link-play");
        const text = $("link").value.trim();
        if (!text) return $("link").focus();
        const found = findLink(text);
        const details = found && linkRead?.link === found ? linkRead.details : null;
        if (details?.kind === "list") return playAll(details, button);
        let link = found || text;
        // A link copied without its scheme, like youtube.com/watch?v=…, is a web link.
        if (!/^[a-z][a-z0-9+.-]*:/i.test(link) && /^[\w-]+(\.[\w-]+)+(\/|$)/.test(link)) link = `https://${link}`;
        await openOnMac({ link }, button, $("open-error"));
    }

    /** Plays a link or the links of a list on the Mac, with the job's progress in `control`, and opens the song once it
     * plays. A failure turns `control` red with Retry, and the error shows in `line`. */
    async function openOnMac(body, control, line) {
        preferPhone();
        clearFailures();
        const button = $("link-play");
        button.disabled = true;
        const asked = ++songAsked;
        try {
            await follow(await api("/api/open", body), control);
            $("link").value = "";
            showLink(null);
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message !== "Stopped") fail(control, line, error);
        } finally {
            button.disabled = !$("link").value.trim();
        }
    }

    // MARK: Link details

    /** The link in the field, also with words or spaces around it, as a link shared from another app often comes with
     * its title. A Spotify URI becomes its link. Without its scheme, a link counts only with a path, like `youtu.be/…`,
     * since a title with a dot in it would read as a link too. */
    function findLink(text) {
        text = text.trim();
        const uri = text.match(/spotify:(track|album|playlist|artist):([A-Za-z0-9]+)/);
        if (uri) return `https://open.spotify.com/${uri[1]}/${uri[2]}`;
        const strip = (link) => link.replace(/[.,;:!?)\]'"]+$/, "");
        const full = text.match(/https?:\/\/[^\s<>"]+/i);
        if (full) return strip(full[0]);
        const bare = text.match(/(?:^|\s)((?:[\w-]+\.)+[a-z]{2,}\/[^\s<>"]*)/i);
        return bare ? `https://${strip(bare[1])}` : null;
    }

    /** What the Mac read from the link in the field: `{ link, details }`, `{ link, reading }` or `{ link, error }`. */
    let linkRead = null;
    let linkTimer = 0;

    /** Reads the link in the field on the Mac, a moment after the text stops changing. */
    function readLinkSoon() {
        clearTimeout(linkTimer);
        const link = findLink($("link").value);
        if (!link) return showLink(null);
        if (linkRead?.link === link) return;
        linkTimer = setTimeout(() => readLink(link), 300);
    }

    async function readLink(link) {
        linkRead = { link, reading: true };
        renderLink();
        let answer;
        try {
            // yt-dlp reads a long playlist page by page, which the Mac allows 40 seconds for.
            answer = await api("/api/link", { link }, 50000);
        } catch (error) {
            answer = { error: error.message };
        }
        if (linkRead?.link !== link) return;
        linkRead = answer.details ? { link, details: answer.details } : { link, error: answer.error || "The Mac couldn't read the link" };
        if (answer.error) report(`reading a link failed: ${answer.error}`, "info");
        renderLink();
    }

    function showLink(read) {
        linkRead = read;
        renderLink();
    }

    /** A cover that the Mac named for the link, loaded through the Mac, since the page loads pictures only from it. */
    const linkCover = (address, large = false) => cover(address ? `/api/linkcover?url=${encodeURIComponent(address)}` : null, large);

    function songTexts(title, artist) {
        const box = document.createElement("div");
        box.className = "grow";
        const name = document.createElement("div");
        name.className = "song-title";
        name.textContent = title;
        const by = document.createElement("div");
        by.className = "song-artist";
        by.textContent = artist || "";
        box.append(name, by);
        return box;
    }

    function lengthPills(seconds) {
        const pills = document.createElement("div");
        pills.className = "pills";
        if (seconds > 0) pills.append(pill(clock(seconds)));
        return pills;
    }

    function renderLink() {
        const box = $("link-details");
        const read = linkRead;
        if (!read || read.error) {
            box.hidden = true;
            box.replaceChildren();
            if (read?.error) {
                $("open-error").textContent = capitalized(read.error);
                $("open-error").hidden = false;
            }
            return;
        }
        box.hidden = false;
        if (read.reading) {
            const row = document.createElement("div");
            row.className = "row song-row link-reading working unknown";
            row.id = "link-reading";
            let host = read.link;
            try {
                host = new URL(read.link).host.replace(/^www\./, "");
            } catch {}
            row.append(linkCover(null), songTexts(host, ""));
            return box.replaceChildren(row);
        }
        const details = read.details;
        if (details.kind === "song") {
            const row = document.createElement("button");
            row.className = "row song-row";
            row.id = "link-song";
            row.append(linkCover(details.cover), songTexts(details.title, details.artist), lengthPills(details.duration));
            row.onclick = () => playEntry({ link: details.link, uri: details.uri }, row, details);
            return box.replaceChildren(row);
        }
        const head = document.createElement("div");
        head.className = "row song-row link-head";
        head.id = "link-head";
        const names = songTexts(details.title, details.artist);
        const listed = details.entries.length;
        const total = Math.max(details.count || listed, listed);
        const count = total > listed ? `${spaced(listed)} of ${spaced(total)} songs` : listed === 1 ? "1 song" : `${spaced(listed)} songs`;
        const pills = document.createElement("div");
        pills.className = "pills";
        const countPill = pill(count);
        countPill.id = "link-count";
        pills.append(countPill);
        names.append(pills);
        const all = document.createElement("button");
        all.className = "button compact primary";
        all.id = "link-play-all";
        const label = document.createElement("span");
        label.className = "label-text";
        label.textContent = "Play all";
        all.append(icon("play.fill"), label);
        all.onclick = () => playAll(details, all);
        const actions = document.createElement("div");
        actions.className = "link-actions";
        actions.append(all);
        const rows = details.entries.map((entry, index) => {
            const row = document.createElement("button");
            row.className = "row song-row link-entry";
            row.dataset.link = entry.link;
            row.dataset.title = entry.title;
            const number = document.createElement("span");
            number.className = "number";
            number.textContent = String(index + 1);
            row.append(number, songTexts(entry.title, entry.artist), lengthPills(entry.duration));
            row.onclick = () => playEntry(entry, row, details);
            return row;
        });
        const place = document.createElement("div");
        place.className = "link-place";
        place.id = "link-album-place";
        place.hidden = true;
        if (details.album) actions.append(albumButton(read.link, pills, countPill, rows, place));
        head.append(linkCover(details.cover, true), names, actions, place);
        box.replaceChildren(head, ...rows);
    }

    /** The song of an album that is being added that a row of the list is: the one with the same page, or the one at
     * the same place when the titles agree, as a Spotify album's songs download from pages that a search found. */
    function albumTrack(status, row, index) {
        const tracks = status?.tracks;
        if (!tracks) return null;
        const same = tracks.find((track) => track.link && track.link === row.dataset.link);
        if (same) return same;
        const letters = (text) => (text || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
        const track = tracks[index];
        if (!track) return null;
        const a = letters(track.title), b = letters(row.dataset.title);
        return a && b && (a.includes(b) || b.includes(a)) ? track : null;
    }

    /** Where a song of an album that is being added got to, in place of its length: Waiting, its percent while it
     * downloads (Slow when it hasn't moved for a while), Added, In library or Failed. */
    function trackPill(track) {
        const percent = track.progress != null ? `${Math.round(track.progress * 100)}%` : null;
        switch (track.state) {
            case "downloading": return pill(track.slow ? `Slow · ${percent || "0%"}` : percent || "0%", "honey");
            case "done": return pill("Added", "sage");
            case "skipped": return pill("In library");
            case "failed": return pill("Failed", "red");
            default: return pill(percent || "Waiting", "muted");
        }
    }

    /** Add Album, for each link: the job on the Mac, kept while the link is shown again. */
    const albums = new Map();

    /** Add Album: the Mac downloads every song of the album into its synced folder, which the iPhone's folder sync
     * brings over. The button shows the songs done (`3 of 12`), then Added, and each row shows where its song got to.
     * A failure turns it red with Retry, which downloads the songs that are still missing, and an add that stopped
     * gets Resume, which goes on from where it stopped. */
    function albumButton(link, pills, count, rows, place) {
        const button = document.createElement("button");
        button.className = "button compact";
        button.id = "link-add-album";
        const label = document.createElement("span");
        label.className = "label-text";
        button.append(icon("plus"), label);
        const line = document.createElement("div");
        line.className = "link-album-line";
        line.append(button);
        const draw = (status) => {
            const done = status?.done && !status.error;
            const running = status && !status.done;
            label.textContent = done ? "Added" : running && status.total > 0 ? `${status.completed} of ${status.total}` : status?.stopped ? "Resume" : "Add Album";
            button.classList.toggle("added", !!done);
            button.disabled = !!done;
            progress(button, running ? (status.total > 0 ? status.progress : undefined) : null);
            // The count goes before the button once it shows the songs done or Added, where the row has room, and
            // stays under the artist beside Add Album or Resume, which leave the title no width.
            if (running || done) button.before(count);
            else pills.prepend(count);
            button.classList.toggle("beside", !!(running || done));
            pills.querySelector(".pill.downloads")?.remove();
            if (status?.total > 0 && !status.synced) pills.append(pill("In Downloads on the Mac", "honey downloads"));
            // The Mac adds the album whatever the page does meanwhile.
            setPlace(place, "Downloading on the Mac · safe to close this page");
            place.hidden = !running;
            rows.forEach((row, index) => {
                const track = albumTrack(status, row, index);
                const pills = row.querySelector(".pills");
                if (!pills) return;
                pills.querySelector(".track")?.remove();
                pills.querySelectorAll(".pill").forEach((length) => (length.hidden = !!track));
                if (track) {
                    const shown = trackPill(track);
                    shown.classList.add("track");
                    pills.append(shown);
                }
                progress(row, track?.state === "downloading" ? track.progress || 0 : null);
            });
        };
        draw(albums.get(link));
        button.onclick = async () => {
            if (button.classList.contains("working")) return;
            clearFailures();
            draw({ done: false, total: 0 });
            try {
                let status = await api("/api/album", { link });
                const token = (button.token = {});
                while (!status.done) {
                    albums.set(link, status);
                    if (button.token === token && button.isConnected) draw(status);
                    await new Promise((resolve) => setTimeout(resolve, 1000));
                    status = await api(`/api/album/${status.id}`);
                }
                albums.set(link, status);
                if (!button.isConnected) return;
                draw(status);
                if (status.error) {
                    const message = status.stopped ? `Stopped at ${status.completed} of ${status.total}` : status.error;
                    fail(button, $("open-error"), new Error(message));
                    // Resume goes on from the songs that the Mac kept.
                    if (status.stopped) label.textContent = "Resume";
                }
            } catch (error) {
                albums.delete(link);
                if (button.isConnected) fail(button, $("open-error"), error);
            }
        };
        return line;
    }

    /** The dim line under a pasted album's head: on one line when it fits, or else broken at its dot, rather than in
     * the middle of `safe to close this page`. */
    function setPlace(place, text) {
        if (place.dataset.text === text) return;
        place.dataset.text = text;
        fitPlace(place);
        placeFit.observe(place);
    }

    function fitPlace(place) {
        const text = place.dataset.text || "";
        place.textContent = text;
        place.style.whiteSpace = "nowrap";
        const fits = place.scrollWidth <= place.clientWidth;
        place.style.whiteSpace = "";
        if (!fits) place.replaceChildren(...text.split(" · ").flatMap((part, index) => (index ? [document.createElement("br"), part] : [part])));
    }

    /** Fits the line again when its width changes, as when it shows or the phone turns. */
    const placeFit = new ResizeObserver((entries) =>
        entries.forEach((entry) => {
            if (entry.target.fittedWidth === entry.contentRect.width) return;
            entry.target.fittedWidth = entry.contentRect.width;
            fitPlace(entry.target);
        })
    );

    /** A Spotify song plays in Spotify on the Mac, and a song of another site in Muskey Player. */
    async function playEntry(entry, row, details) {
        if (row.classList.contains("working")) return;
        const artist = row.querySelector(".song-artist");
        const link = details.site === "Spotify" && entry.uri ? entry.uri : entry.link;
        preferPhone();
        clearFailures();
        const asked = ++songAsked;
        try {
            await follow(await api("/api/open", { link }), row);
            $("link").value = "";
            showLink(null);
            $("link-play").disabled = true;
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message === "Stopped") return;
            progress(row, null);
            row.classList.add("failed");
            artist.dataset.artist = artist.textContent;
            artist.textContent = error.message;
            setTimeout(() => {
                row.classList.remove("failed");
                artist.textContent = artist.dataset.artist;
            }, 6000);
        }
    }

    /** Play all: a Spotify list plays in Spotify, and the songs of another site's list play one after the other in
     * Muskey Player, each downloaded when its turn comes. */
    function playAll(details, control) {
        const body = details.site === "Spotify" && details.uri ? { link: details.uri } : { links: details.entries.map((entry) => entry.link) };
        return openOnMac(body, control, $("open-error"));
    }

    /** The file of the last upload that failed, which Retry sends again. */
    let uploadFile = null;

    function chooseFile(event) {
        const row = $("upload");
        if (row.classList.contains("working")) return;
        // The ✕ of a failed upload forgets the file, and the next tap picks another one.
        if (event?.target?.closest?.("#upload-dismiss")) {
            uploadFile = null;
            return clearFailures();
        }
        if (row.classList.contains("failed") && uploadFile) {
            preferPhone();
            return sendFile(uploadFile);
        }
        // The picker answers outside the tap, so the audio is allowed to start here and plays once a file is picked.
        if (output !== "phone" && phoneByDefault()) player.unlock();
        $("upload-file").value = "";
        // A picker closed without a file leaves the audio that was started for it running, which on iOS keeps another
        // app's music paused. One handler, so that pickers opened again don't pile them up.
        $("upload-file").oncancel = () => { if (output !== "phone") player.relock(); };
        $("upload-file").click();
    }

    /** Counts the songs asked for. A song that took long to download or to send opens the song view only when no
     * other song was asked for meanwhile, or it would close the view of the song that the person moved on to. */
    let songAsked = 0;

    /** A file of this phone is sent to the Mac, with its progress as a fill in the row, and plays there. */
    async function sendFile(file) {
        const asked = ++songAsked;
        const row = $("upload");
        uploadFile = file;
        clearFailures();
        progress(row, 0);
        report(`sending ${file.name} (${(file.size / 1e6).toFixed(1)} MB)`, "info");
        try {
            const job = await new Promise((resolve, reject) => {
                const request = new XMLHttpRequest();
                request.open("POST", "/api/upload");
                request.setRequestHeader("Content-Type", "application/octet-stream");
                request.setRequestHeader("X-File-Name", encodeURIComponent(file.name));
                request.upload.onprogress = (event) => {
                    if (event.lengthComputable) progress(row, event.loaded / event.total);
                };
                request.onload = () => {
                    if (request.status === 200) return resolve(JSON.parse(request.responseText));
                    reject(new Error(request.responseText || `The Mac answered ${request.status}`));
                };
                request.onerror = () => reject(new Error("The file didn't reach the Mac"));
                request.send(file);
            });
            progress(row, undefined);
            await follow(job, row);
            uploadFile = null;
            await refreshState();
            if (asked === songAsked) openSong();
        } catch (error) {
            if (error.message === "Stopped") return;
            report(`sending ${file.name} failed: ${error.message}`);
            fail(row, $("open-error"), error);
        }
    }

    // MARK: Settings

    // MARK: Song title

    /** Where the song view shows the title and artist: below the record, on the dimmed cover, in the top row, or
     * along the grooves. Kept on this phone. */
    const TITLE_KEY = "muskey.songTitle";
    const TITLE_PLACES = ["below", "cover", "bar", "grooves"];
    function titlePlace() {
        try {
            const place = localStorage.getItem(TITLE_KEY);
            return TITLE_PLACES.includes(place) ? place : "below";
        } catch {
            return "below";
        }
    }
    document.documentElement.dataset.songTitle = titlePlace();
    $("title-choice").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-title]");
        if (!button) return;
        try {
            localStorage.setItem(TITLE_KEY, button.dataset.title);
        } catch {}
        document.documentElement.dataset.songTitle = button.dataset.title;
        drawSettings();
    });

    function drawSettings() {
        const place = document.documentElement.dataset.songTitle;
        for (const button of $("title-choice").querySelectorAll("button")) button.setAttribute("aria-pressed", String(button.dataset.title === place));
        const choice = streamChoice();
        for (const button of $("stream-choice").querySelectorAll("button")) button.setAttribute("aria-pressed", String(button.dataset.stream === choice));
        $("stream-note").textContent = choice === "uncompressed" ? "~700MB/h (can stutter on slower connections)" : webCodecs ? "~70MB/h" : "~70MB/h with a 5 second buffering delay";
        $("stream-https").hidden = webCodecs || location.protocol === "https:";
        const pair = skipPair();
        for (const button of $("skip-choice").querySelectorAll("button")) button.setAttribute("aria-pressed", String(button.dataset.skip === pair));
    }

    $("skip-choice").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-skip]");
        if (button && button.dataset.skip !== skipPair()) setSkipPair(button.dataset.skip);
    });

    // MARK: Gestures

    /** The sheet that lists what the touches of the song view do. A pill in the song view's top row shows it on the
     * first songs opened, until the pill is dismissed or the sheet is seen. */
    const GESTURES_KEY = "muskey:gestures-hint";
    const GESTURES_HINT_OPENS = 3;
    function gesturesHintShown() {
        try {
            const count = Number(localStorage.getItem(GESTURES_KEY) || 0);
            return count < GESTURES_HINT_OPENS ? count : null;
        } catch {
            return null;
        }
    }
    function forgetGesturesHint() {
        $("gestures-hint").hidden = true;
        try {
            localStorage.setItem(GESTURES_KEY, String(GESTURES_HINT_OPENS));
        } catch {}
    }
    /** Shows the pill for a song view that just opened, and counts the opening. */
    function offerGestures() {
        const count = gesturesHintShown();
        $("gestures-hint").hidden = count == null;
        if (count == null) return;
        try {
            localStorage.setItem(GESTURES_KEY, String(count + 1));
        } catch {}
    }
    function showGestures(shown) {
        $("gestures").hidden = !shown;
        if (!shown) return;
        forgetGesturesHint();
        $("gestures").querySelector(".settings-sheet").scrollTop = 0;
    }
    $("settings-gestures").onclick = () => {
        showSettings(false);
        showGestures(true);
    };
    $("dock-gestures").onclick = () => showGestures(true);
    $("gestures-hint-open").onclick = () => showGestures(true);
    $("gestures-hint-close").onclick = forgetGesturesHint;
    $("gestures-close").onclick = () => showGestures(false);
    $("gestures").addEventListener("click", (event) => {
        if (event.target === $("gestures")) showGestures(false);
    });

    function showSettings(shown) {
        $("settings").hidden = !shown;
        if (shown) drawSettings();
    }

    $("settings-open").onclick = () => showSettings(true);
    $("settings-close").onclick = () => showSettings(false);
    $("settings").addEventListener("click", (event) => {
        if (event.target === $("settings")) showSettings(false);
    });
    $("stream-choice").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-stream]");
        if (!button || button.dataset.stream === streamChoice()) return;
        try {
            localStorage.setItem(STREAM_KEY, button.dataset.stream);
        } catch {}
        drawSettings();
        report(`stream: ${button.dataset.stream} picked`, "info");
        // A phone that listens switches streams inside this tap, which iOS asks of a sound that starts.
        if (output !== "phone") return;
        player.stop();
        player.start().catch((error) => report(`audio refused: ${error.name} ${error.message}`));
    });

    // MARK: Install

    /** Install Muskey floats at the bottom of Home, as on legume, 2 seconds after the page loads: with Install where the
     * browser offers its install dialog (Chrome, Android, over HTTPS), or with the steps of the Share menu on an iPhone
     * or iPad. Android always gets the button, and without the dialog (Incognito, plain HTTP) a tap on it shows the
     * steps of Chrome's menu. A hidden pill stays away for 21 days. */
    const INSTALL_HIDDEN_KEY = "muskey:install-hidden";
    const INSTALL_QUIET_DAYS = 21;
    const appleTouch = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
    const android = /Android/i.test(navigator.userAgent);
    let installPrompt = null;
    let installReady = false;
    let installSteps = false;

    function installHidden() {
        try {
            const at = Number(localStorage.getItem(INSTALL_HIDDEN_KEY));
            return at > 1 && Date.now() - at < INSTALL_QUIET_DAYS * 86400000;
        } catch {
            return false;
        }
    }

    function hideInstall() {
        try {
            localStorage.setItem(INSTALL_HIDDEN_KEY, String(Date.now()));
        } catch {}
        drawInstall();
    }

    function drawInstall() {
        const pill = $("install");
        const shown = installReady && !standalone && !installHidden() && !$("home").hidden && (installPrompt !== null || appleTouch || android);
        document.documentElement.classList.toggle("has-install-pill", shown);
        if (!shown) {
            pill.classList.remove("open");
            pill.hidden = true;
            return;
        }
        $("install-button").hidden = installSteps || !(installPrompt || android);
        $("install-share").hidden = Boolean(installPrompt) || android || !appleTouch;
        $("install-menu").hidden = !installSteps;
        if (pill.hidden) {
            pill.hidden = false;
            // The next frame, so the pill eases in from below.
            requestAnimationFrame(() => pill.classList.add("open"));
        }
    }

    addEventListener("beforeinstallprompt", (event) => {
        event.preventDefault();
        installPrompt = event;
        installSteps = false;
        drawInstall();
    });
    addEventListener("appinstalled", hideInstall);
    setTimeout(() => {
        installReady = true;
        drawInstall();
    }, 2000);

    // MARK: Files on the Mac

    /** What the Files screen asked for last, so an older answer that comes later is dropped. */
    let filesAsked = null;
    let filesTimer = 0;
    /** The folder that the Files screen shows, by its ID, or null at the top. */
    let filesDir = null;
    const SORT_KEY = "muskey:files-sort";
    let filesSort = (() => {
        try {
            return localStorage.getItem(SORT_KEY) === "added" ? "added" : "name";
        } catch {
            return "name";
        }
    })();

    function openFiles() {
        clearFailures();
        show("files");
        if (history.state?.files !== true) {
            filesDir = null;
            history.pushState({ files: true, dir: null }, "");
        }
        loadFiles();
    }

    /** A folder opens over the one that holds it, which keeps its place in the list for the way back. */
    function openFolder(id) {
        history.replaceState({ ...history.state, scroll: scrollY }, "");
        history.pushState({ files: true, dir: id }, "");
        filesDir = id;
        $("files-search").value = "";
        loadFiles(0);
    }

    /** The search over every folder while the search bar has words, the folder otherwise. */
    async function loadFiles(scroll) {
        const query = $("files-search").value.trim();
        const asked = `${query}|${filesDir}|${filesSort}`;
        filesAsked = asked;
        let answer;
        try {
            answer = query
                ? await api(`/api/files?q=${encodeURIComponent(query)}`)
                : await api(`/api/folder?id=${encodeURIComponent(filesDir ?? "")}&sort=${filesSort}`);
        } catch (error) {
            answer = { folders: -1, files: [], more: false, error: error.message };
        }
        if (asked !== filesAsked) return;
        $("files-title").textContent = (!query && answer.name) || "Files on the Mac";
        $("files-close").setAttribute("aria-label", filesDir ? "Close folder" : "Close files");
        $("files-more").hidden = !answer.more;
        const sections = query ? searchSections(answer) : folderSections(answer);
        if (!sections.length) {
            const empty = document.createElement("div");
            empty.className = "empty";
            empty.textContent = answer.error ?? (answer.folders === 0 ? "Add folders in Muskey's Settings > Remote to list their songs here" : query ? "No songs match" : "No songs");
            if (answer.error) {
                // The list that couldn't load: the reason, and a button that asks again.
                const retry = document.createElement("button");
                retry.className = "button compact retry";
                retry.textContent = "Retry";
                retry.onclick = () => {
                    retry.disabled = true;
                    loadFiles(scrollY);
                };
                empty.append(retry);
            }
            $("files-list").replaceChildren(empty);
        } else {
            $("files-list").replaceChildren(...sections);
        }
        drawLetters();
        if (scroll !== undefined) scrollTo(0, scroll);
    }

    function filesSection(label, rows, extra) {
        const section = document.createElement("section");
        section.className = "section";
        const head = document.createElement("div");
        head.className = "label";
        const text = document.createElement("span");
        text.textContent = label;
        head.append(text);
        if (extra) head.append(extra);
        const card = document.createElement("div");
        card.className = "card";
        card.append(...rows);
        section.append(head, card);
        return section;
    }

    function searchSections(answer) {
        return answer.files.length ? [filesSection("Songs", answer.files.map((file) => fileRow(file, true)))] : [];
    }

    function folderSections(answer) {
        const sections = [];
        if (answer.subfolders?.length) sections.push(filesSection("Folders", answer.subfolders.map(folderRow)));
        if (answer.recent?.length) sections.push(filesSection("Recently added", answer.recent.map((file) => fileRow(file, true))));
        if (answer.files?.length) {
            // A long list sorted by name gets a heading for each letter, and the letters down the right edge.
            const lettered = filesSort === "name" && answer.files.length > 40;
            const rows = [];
            let last = null;
            for (const file of answer.files) {
                const letter = letterOf(file.title);
                if (lettered && letter !== last) {
                    const head = document.createElement("div");
                    head.className = "letter-head";
                    head.dataset.letter = letter;
                    head.textContent = letter;
                    rows.push(head);
                    last = letter;
                }
                rows.push(fileRow(file, false));
            }
            sections.push(filesSection("Songs", rows, sortControl()));
        }
        return sections;
    }

    /** The first letter of a name without its accents, or # for a digit or a symbol. */
    function letterOf(name) {
        const first = name.normalize("NFD").replace(/[\u0300-\u036f]/g, "").charAt(0).toUpperCase();
        return first >= "A" && first <= "Z" ? first : "#";
    }

    /** Counts of five digits and more are grouped by a narrow no-break space. */
    const spaced = (count) => (count >= 10000 ? String(count).replace(/\B(?=(\d{3})+(?!\d))/g, "\u202f") : String(count));

    function fileRow(file, withFolder) {
        const row = document.createElement("button");
        row.className = "row song-row file-row";
        const texts = document.createElement("div");
        texts.className = "grow";
        const title = document.createElement("div");
        title.className = "song-title";
        title.textContent = file.title;
        texts.append(title);
        if (withFolder) {
            const folder = document.createElement("div");
            folder.className = "song-artist";
            folder.textContent = file.folder;
            texts.append(folder);
        }
        row.append(icon("music.note"), texts);
        row.onclick = () => playSong(file, row);
        return row;
    }

    function folderRow(folder) {
        const row = document.createElement("button");
        row.className = "row song-row file-row folder-row";
        const name = document.createElement("div");
        name.className = "grow song-title";
        name.textContent = folder.name;
        const chevron = document.createElement("span");
        chevron.className = "icon chevron";
        row.append(icon("folder"), name, pill(spaced(folder.count)), chevron);
        row.onclick = () => openFolder(folder.id);
        return row;
    }

    function sortControl() {
        const control = document.createElement("div");
        control.className = "sort";
        control.setAttribute("role", "group");
        control.setAttribute("aria-label", "Sort");
        for (const [value, label] of [["name", "Name"], ["added", "Added"]]) {
            const button = document.createElement("button");
            button.textContent = label;
            button.setAttribute("aria-pressed", String(filesSort === value));
            button.onclick = () => {
                if (filesSort === value) return;
                filesSort = value;
                try {
                    localStorage.setItem(SORT_KEY, value);
                } catch {}
                loadFiles(scrollY);
            };
            control.append(button);
        }
        return control;
    }

    /** The letters of the headings down the right edge. A touch on one, or a slide along them, scrolls to its songs. */
    function drawLetters() {
        const heads = [...$("files-list").querySelectorAll(".letter-head")];
        const strip = $("files-letters");
        strip.hidden = heads.length < 2;
        strip.replaceChildren(...heads.map((head) => {
            const letter = document.createElement("span");
            letter.textContent = head.dataset.letter;
            return letter;
        }));
    }

    function scrollToLetter(event) {
        const target = document.elementFromPoint(innerWidth - 12, event.clientY);
        const letter = target?.closest?.("#files-letters span")?.textContent;
        if (!letter) return;
        const head = $("files-list").querySelector(`.letter-head[data-letter="${CSS.escape(letter)}"]`);
        if (!head) return;
        // The heading stops under the bar with the search bar, which stays at the top.
        head.style.scrollMarginTop = `${$("files").querySelector(".files-top").offsetHeight}px`;
        head.scrollIntoView({ block: "start" });
    }

    $("files-letters").addEventListener("pointerdown", (event) => {
        event.preventDefault();
        $("files-letters").setPointerCapture(event.pointerId);
        scrollToLetter(event);
    });
    $("files-letters").addEventListener("pointermove", (event) => {
        if ($("files-letters").hasPointerCapture(event.pointerId)) scrollToLetter(event);
    });

    // MARK: Recording

    // The sensitivity of each kind, in the HUD's order, with its symbols. A double-tap puts a row back at the middle.
    const KINDS = [
        { name: "silence", label: "Silence", symbol: "speaker.slash.fill" },
        { name: "noise", label: "Noise", symbol: "aqi.medium" },
        { name: "speech", label: "Speech", symbol: "text.bubble.fill" },
    ];
    const KIND_TITLES = { music: "Music", speech: "Speech", noise: "Noise", silence: "Silence" };
    const STANDARD_SENSITIVITY = 0.5;
    const cssColor = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

    /** The phone's name on the Mac's HUD. */
    function deviceName() {
        const agent = navigator.userAgent;
        if (/iPhone/.test(agent)) return "iPhone";
        if (/iPad/.test(agent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1)) return "iPad";
        if (/Android/.test(agent)) return "Android phone";
        return "Browser";
    }

    /** The phone's microphone, recorded on the Mac: the samples go there a quarter second at a time, each with the frame
     * that it starts at, so a request that is lost leaves a gap of silence instead of shifting what follows. Requests
     * that fail are sent again, and up to a minute waits for a Mac that doesn't answer. */
    const phoneMic = (() => {
        let context = null;
        let stream = null;
        let node = null;
        let id = null;
        let queued = [];
        let pending = [];
        let pendingFrames = 0;
        let framesQueued = 0;
        let sending = false;
        let active = false;
        let level = -100;
        let peakAt = 0;
        let ended = null;

        function take(samples) {
            if (!active || !context) return;
            let squares = 0;
            for (let i = 0; i < samples.length; i++) squares += samples[i] * samples[i];
            const db = 10 * Math.log10(Math.max(squares / samples.length, 1e-10));
            if (db >= level || performance.now() - peakAt > 120) {
                level = db;
                peakAt = performance.now();
            }
            pending.push(samples);
            pendingFrames += samples.length;
            if (pendingFrames >= context.sampleRate / 4) cut();
        }

        function cut() {
            if (!pendingFrames || !context) return;
            const data = new Int16Array(pendingFrames);
            let at = 0;
            for (const piece of pending) {
                for (let i = 0; i < piece.length; i++) data[at++] = Math.max(-32768, Math.min(32767, Math.round(piece[i] * 32767)));
            }
            queued.push({ at: framesQueued, data });
            framesQueued += pendingFrames;
            pending = [];
            pendingFrames = 0;
            const limit = context.sampleRate * 60;
            while (queued.length && framesQueued - queued[0].at > limit) queued.shift();
            send();
        }

        async function send() {
            if (sending || !id) return;
            sending = true;
            while (queued.length && id) {
                const chunk = queued[0];
                const mine = id;
                try {
                    const response = await fetch(`/api/mic/samples?id=${mine}&at=${chunk.at}`, {
                        method: "POST",
                        headers: { "Content-Type": "application/octet-stream" },
                        body: chunk.data.buffer,
                    });
                    if (response.status === 410) {
                        // The Mac stopped the recording: Stop or Cancel on the Mac, or it heard nothing for too long.
                        report("recording: the Mac stopped taking this phone's microphone", "info");
                        teardown();
                        ended?.();
                        break;
                    }
                    if (!response.ok) throw new Error(`answered ${response.status}`);
                    if (queued[0] === chunk) queued.shift();
                } catch (error) {
                    if (mine !== id) break;
                    await new Promise((resolve) => setTimeout(resolve, 500));
                }
            }
            sending = false;
        }

        function stopTracks() {
            for (const track of stream?.getTracks() ?? []) {
                track.onended = null;
                track.stop();
            }
            stream = null;
        }

        function teardown() {
            active = false;
            stopTracks();
            try {
                node?.disconnect();
            } catch {}
            node = null;
            context?.close().catch(() => {});
            context = null;
            id = null;
            queued = [];
            pending = [];
            pendingFrames = 0;
            level = -100;
            // The phone's sound plays as music again, not as a call.
            if (navigator.audioSession) navigator.audioSession.type = output === "phone" ? "playback" : "auto";
        }

        return {
            get active() {
                return active;
            },
            get level() {
                return level;
            },
            /** The phone's microphone starts, then the Mac's recording; the first samples wait for the Mac's answer. */
            async start(onEnd) {
                if (active) return;
                if (!window.isSecureContext || !navigator.mediaDevices?.getUserMedia) throw new Error("The phone's microphone needs HTTPS");
                ended = onEnd;
                if (navigator.audioSession) navigator.audioSession.type = "play-and-record";
                // Made in the tap, which iOS needs before it lets the audio run.
                context = new AudioContext();
                const resumed = context.resume().catch(() => {});
                try {
                    // Music needs the sound as it is: no echo removal, no noise removal and no automatic volume.
                    stream = await navigator.mediaDevices.getUserMedia({
                        audio: { echoCancellation: false, noiseSuppression: false, autoGainControl: false, channelCount: 1 },
                    });
                } catch (error) {
                    teardown();
                    throw new Error(error.name === "NotAllowedError" ? "Microphone not allowed on this phone" : error.message);
                }
                await resumed;
                const source = context.createMediaStreamSource(stream);
                const silent = context.createGain();
                silent.gain.value = 0;
                silent.connect(context.destination);
                if (context.audioWorklet) {
                    await context.audioWorklet.addModule("/web/mic-worklet.js");
                    node = new AudioWorkletNode(context, "muskey-mic", { numberOfInputs: 1, numberOfOutputs: 1, outputChannelCount: [1] });
                    node.port.onmessage = (event) => take(event.data);
                } else {
                    node = context.createScriptProcessor(4096, 1, 1);
                    node.onaudioprocess = (event) => take(new Float32Array(event.inputBuffer.getChannelData(0)));
                }
                source.connect(node);
                node.connect(silent);
                queued = [];
                pending = [];
                pendingFrames = 0;
                framesQueued = 0;
                active = true;
                for (const track of stream.getAudioTracks()) {
                    // iOS ends the microphone when another app takes it, like a call.
                    track.onended = () => {
                        if (!active) return;
                        report("recording: the phone's microphone ended", "info");
                        stop();
                    };
                }
                try {
                    const answer = await api("/api/mic", { action: "start", source: "phone", rate: context.sampleRate, device: deviceName() });
                    if (!active) return;
                    id = answer?.id ?? null;
                } catch (error) {
                    teardown();
                    throw error;
                }
                report(`recording: this phone's microphone records at ${context.sampleRate} Hz`, "info");
                send();
            },
            /** What was heard reaches the Mac, then the Mac writes the song file. */
            async stop() {
                if (!context) return api("/api/mic", { action: "stop" });
                cut();
                active = false;
                stopTracks();
                const deadline = performance.now() + 6000;
                while (queued.length && id && performance.now() < deadline) {
                    send();
                    await new Promise((resolve) => setTimeout(resolve, 100));
                }
                teardown();
                return api("/api/mic", { action: "stop" });
            },
            cancel() {
                teardown();
                return api("/api/mic", { action: "cancel" });
            },
            /** The audio stopped while the page was hidden: it runs again, or the recording keeps what came. */
            wake() {
                if (!active || !context) return;
                if (context.state !== "running") context.resume().catch(() => {});
                if (stream && stream.getAudioTracks().every((track) => track.readyState === "ended")) stop();
            },
        };
        function stop() {
            phoneMicStop();
        }
    })();
    document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") phoneMic.wake(); });

    let recordOpen = false;
    /** When the recording ended, while the view waits for the Mac to play it. */
    let recordEnded = 0;
    /** Stop or Cancel was pressed on this phone, which shows Finishing until the Mac answers. */
    let recordStopping = false;
    let recordCancelled = false;
    let recordPoll = null;
    /** The paused state that this phone asked for, until the Mac's state shows it. */
    let recordPausing = null;

    function openRecord() {
        if (open) {
            open = false;
            closeSheet();
            setDock(0, false);
        }
        recordOpen = true;
        recordEnded = 0;
        show("record");
        if (history.state?.record !== true) {
            if (history.state?.song === true) history.replaceState({ record: true }, "");
            else history.pushState({ record: true }, "");
        }
        drawRecord();
        pollRecord();
    }

    /** The view closes and the recording goes on, shown on the Now playing row. */
    function leaveRecord() {
        recordOpen = false;
        recordStopping = false;
        recordCancelled = false;
        show("home");
        loadSongs();
    }

    /** While a recording shows or this phone records, the state is asked for every 400 ms. */
    function pollRecord() {
        clearTimeout(recordPoll);
        if (!recordOpen && !phoneMic.active) return;
        recordPoll = setTimeout(async () => {
            if (document.visibilityState === "visible") await refreshState().catch(() => {});
            pollRecord();
        }, 400);
    }

    function recordFailed(message) {
        const line = recordOpen ? $("rec-error") : $("record-error");
        line.textContent = message;
        line.hidden = false;
    }

    async function startRecording(source) {
        $("record-error").hidden = true;
        $("rec-error").hidden = true;
        if (state?.mic) return openRecord();
        const row = $(source === "phone" ? "record-phone" : "record-mac");
        row.disabled = true;
        try {
            if (source === "phone") {
                // The phone's own speaker would be recorded too.
                if (output === "phone") player.hold();
                await phoneMic.start(() => refreshState());
            } else {
                await api("/api/mic", { action: "start", source: "mac" });
            }
            recordStopping = false;
            recordCancelled = false;
            await refreshState().catch(() => {});
            openRecord();
        } catch (error) {
            recordFailed(error.message);
        } finally {
            row.disabled = false;
            drawRecordRows();
        }
    }

    async function phoneMicStop() {
        recordStopping = true;
        drawRecord();
        try {
            await phoneMic.stop();
        } catch (error) {
            recordStopping = false;
            recordFailed(error.message);
        }
        refreshState();
    }

    async function stopRecording() {
        if (phoneMic.active) return phoneMicStop();
        recordStopping = true;
        drawRecord();
        try {
            await api("/api/mic", { action: "stop" });
        } catch (error) {
            recordStopping = false;
            recordFailed(error.message);
        }
        refreshState();
    }

    async function pauseRecording() {
        const pause = !(recordPausing ?? Boolean(state?.mic?.paused));
        recordPausing = pause;
        drawRecord();
        try {
            await api("/api/mic", { action: pause ? "pause" : "resume" });
            await refreshState().catch(() => {});
        } catch (error) {
            recordFailed(error.message);
        }
        recordPausing = null;
        drawRecord();
    }

    async function cancelRecording() {
        recordStopping = true;
        recordCancelled = true;
        drawRecord();
        try {
            await (phoneMic.active ? phoneMic.cancel() : api("/api/mic", { action: "cancel" }));
        } catch (error) {
            recordStopping = false;
            recordCancelled = false;
            recordFailed(error.message);
        }
        refreshState();
    }

    /** The phone's microphone needs a secure page: over plain HTTP, the row says where it works. */
    function drawRecordRows() {
        const secure = window.isSecureContext && Boolean(navigator.mediaDevices?.getUserMedia);
        $("record-phone").disabled = !secure;
        $("record-phone-hint").hidden = secure;
    }

    const recordClock = (s) => {
        const whole = Math.floor(s);
        return whole >= 3600 ? `${Math.floor(whole / 3600)}:${String(Math.floor(whole / 60) % 60).padStart(2, "0")}:${String(whole % 60).padStart(2, "0")}` : clock(whole);
    };

    function drawRecord() {
        if (!recordOpen) return;
        const mic = state?.mic;
        const finishing = Boolean(mic?.finishing) || recordStopping || !mic;
        $("rec-stop").hidden = finishing || false;
        $("rec-cancel").hidden = finishing || Boolean(mic?.failed);
        $("rec-pause").hidden = finishing || Boolean(mic?.failed);
        $("rec-finishing").hidden = !finishing;
        if (!mic) {
            // The recording ended: it plays on the Mac once its song file is written, and the song view shows it.
            if (!recordEnded) recordEnded = performance.now();
            if (!recordCancelled && state?.recording && state.title) {
                recordOpen = false;
                recordStopping = false;
                recordEnded = 0;
                history.replaceState({ song: true }, "");
                return openSong();
            }
            if (recordCancelled || performance.now() - recordEnded > 8000) {
                recordEnded = 0;
                if (history.state?.record === true) history.back();
                else leaveRecord();
            }
            $("rec-orb").classList.add("done");
            return;
        }
        recordEnded = 0;
        // A Pause or Resume that was just tapped shows at once, before the Mac's state says so.
        const paused = recordPausing ?? Boolean(mic.paused);
        $("rec-time").textContent = recordClock(mic.seconds);
        $("rec-time").parentElement.classList.toggle("paused", paused);
        $("rec-pause-label").textContent = paused ? "Resume" : "Pause";
        $("rec-pause-icon").style.setProperty("--symbol", `url(/api/symbol/${paused ? "record.circle" : "pause.fill"})`);
        $("rec-orb").classList.toggle("paused", paused);
        const heard = $("rec-heard");
        heard.textContent = mic.failed ? "No input" : paused ? "Paused" : KIND_TITLES[mic.heard] ?? "Waiting";
        heard.className = `pill${mic.heard && !paused ? ` kind-${mic.heard}` : ""}`;
        const key = parseKey(mic.key);
        const keyLine = $("rec-key");
        keyLine.replaceChildren();
        if (key) keyLine.append(keyName(key));
        else keyLine.textContent = mic.heardMusic ? "Finding the key" : "Waiting for music";
        keyLine.className = `rec-key${key ? " found" : ""}${key && !mic.heardMusic ? " faint" : ""}`;
        const device = $("rec-device");
        device.className = `rec-device${mic.failed || mic.tried ? " failed" : ""}`;
        device.textContent = mic.failed ? "No microphone input" : mic.tried ? `${mic.tried} unavailable → ${mic.device}` : mic.device;
        drawLevel(paused ? -100 : phoneMic.active ? phoneMic.level : mic.level, !paused && mic.heard === "music");
        drawParts($("rec-strip"), mic.parts, true);
        drawSense(recordRows, mic.sensitivity, mic.marks, mic.heard);
    }

    /** The orb glows and the meter fills with the level, from −60 dBFS to 0. */
    function drawLevel(db, music) {
        const glow = Math.min(1, Math.max(0, (db + 50) / 50));
        $("rec-orb").classList.remove("done");
        $("rec-orb").classList.toggle("music", music);
        $("rec-orb").style.setProperty("--glow", glow.toFixed(3));
        const meter = $("rec-level");
        const fill = Math.min(1, Math.max(0, (db + 60) / 60));
        meter.style.width = `${(fill * 100).toFixed(1)}%`;
        meter.classList.toggle("loud", db > -3);
    }

    /** The parts of a recording: bars of its level, each in the colour of its kind, strong where the music is used for
     * the key. A strip that records keeps its scale and doubles it as the recording grows, so its bars stay put. */
    function drawParts(canvas, parts, live) {
        const box = canvas.getBoundingClientRect();
        if (!box.width || !parts) return;
        const ratio = devicePixelRatio || 1;
        if (canvas.width !== Math.round(box.width * ratio) || canvas.height !== Math.round(box.height * ratio)) {
            canvas.width = Math.round(box.width * ratio);
            canvas.height = Math.round(box.height * ratio);
        }
        const context = canvas.getContext("2d");
        context.setTransform(ratio, 0, 0, ratio, 0, 0);
        context.clearRect(0, 0, box.width, box.height);
        let span = parts.duration || 1;
        if (live) {
            span = 30;
            while (span < parts.duration) span *= 2;
        }
        const colors = Object.fromEntries(Object.keys(KIND_TITLES).map((kind) => [kind, cssColor(`--kind-${kind}`)]));
        const ink = cssColor("--ink");
        const xOf = (time) => (time / span) * box.width;
        if (!live) {
            // The line under the waveform: each part in its colour, the music used for the key solid.
            for (const [start, end, kind, used] of parts.pieces) {
                context.globalAlpha = used ? 1 : 0.4;
                context.fillStyle = used ? colors.music : colors[kind];
                const x = xOf(start), width = Math.max(1, xOf(end) - x - 1);
                context.beginPath();
                context.roundRect(x, 3, width, box.height - 6, 3);
                context.fill();
            }
            context.globalAlpha = 1;
            return;
        }
        const levels = bytes(parts.levels || "");
        const cell = 0.25;
        const step = 3;
        let piece = 0;
        for (let x = 0; x < xOf(parts.duration); x += step) {
            const from = (x / box.width) * span, to = ((x + step) / box.width) * span;
            let loudest = 0;
            for (let i = Math.floor(from / cell); i < Math.min(levels.length, Math.ceil(to / cell)); i++) loudest = Math.max(loudest, levels[i]);
            while (piece < parts.pieces.length - 1 && parts.pieces[piece][1] <= from) piece++;
            const [, , kind, used] = parts.pieces[piece] ?? [0, 0, "silence", 0];
            const height = Math.max(2, ((loudest / 255) ** 1.4) * (box.height - 12));
            // The newest quarter seconds wait for the next window of the Mac's classifier, which a pause holds back.
            const waiting = parts.scored !== undefined && from >= parts.scored && kind !== "silence";
            context.globalAlpha = used ? 1 : waiting ? 0.3 : 0.55;
            context.fillStyle = used ? colors.music : waiting ? ink : colors[kind];
            context.beginPath();
            context.roundRect(x, (box.height - height) / 2, step - 1, height, 1);
            context.fill();
        }
        context.globalAlpha = 1;
    }

    /** Three rows that set how readily each kind is heard. A row that was moved keeps its value for a moment, so the
     * answers to the requests sent while it moved don't make it jump back. */
    function senseRows(container) {
        container.replaceChildren();
        const rows = {};
        for (const kind of KINDS) {
            const row = document.createElement("div");
            row.className = "sense";
            row.style.setProperty("--kind", `var(--kind-${kind.name})`);
            row.innerHTML = `<span class="icon" style="--symbol: ${symbol(kind.symbol)}"></span><span class="sense-name">${kind.label}</span><div class="sense-track" role="slider" tabindex="0" aria-label="${kind.label}" aria-valuemin="0" aria-valuemax="100"><span class="sense-fill"></span><span class="sense-mark" hidden></span><span class="sense-thumb"></span></div>`;
            const track = row.querySelector(".sense-track");
            const entry = { row, track, value: STANDARD_SENSITIVITY, heldUntil: 0, sentAt: 0, timer: null };
            const valueAt = (x) => {
                const area = track.getBoundingClientRect();
                return Math.min(1, Math.max(0, (x - area.left) / area.width));
            };
            const set = (value, final) => {
                entry.value = Math.round(value * 100) / 100;
                entry.heldUntil = performance.now() + 1500;
                placeSense(entry);
                clearTimeout(entry.timer);
                const go = () => {
                    entry.sentAt = performance.now();
                    api("/api/mic", { action: "sensitivity", [kind.name]: entry.value }).then(() => refreshState()).catch((error) => recordFailed(error.message));
                };
                if (final || performance.now() - entry.sentAt > 150) go();
                else entry.timer = setTimeout(go, 150);
            };
            let lastTap = { at: 0, x: 0 };
            track.addEventListener("pointerdown", (event) => {
                event.preventDefault();
                const now = performance.now();
                // A second tap where the first one landed; a tap that starts a drag elsewhere moves the row.
                if (now - lastTap.at < 320 && Math.abs(event.clientX - lastTap.x) < 24) {
                    lastTap = { at: 0, x: 0 };
                    return set(STANDARD_SENSITIVITY, true);
                }
                lastTap = { at: now, x: event.clientX };
                set(valueAt(event.clientX));
                const move = (moved) => {
                    if (moved.pointerId === event.pointerId) set(valueAt(moved.clientX));
                };
                const up = (lifted) => {
                    if (lifted.pointerId !== event.pointerId) return;
                    removeEventListener("pointermove", move);
                    removeEventListener("pointerup", up);
                    removeEventListener("pointercancel", up);
                    set(entry.value, true);
                };
                addEventListener("pointermove", move);
                addEventListener("pointerup", up);
                addEventListener("pointercancel", up);
            });
            track.addEventListener("keydown", (event) => {
                const by = { ArrowLeft: -0.05, ArrowDown: -0.05, ArrowRight: 0.05, ArrowUp: 0.05 }[event.key];
                if (by === undefined) return;
                event.preventDefault();
                set(Math.min(1, Math.max(0, entry.value + by)), true);
            });
            rows[kind.name] = entry;
            container.append(row);
        }
        return rows;
    }

    function placeSense(entry) {
        const percent = `${(entry.value * 100).toFixed(1)}%`;
        entry.row.querySelector(".sense-fill").style.width = percent;
        entry.row.querySelector(".sense-thumb").style.left = percent;
        entry.track.setAttribute("aria-valuenow", String(Math.round(entry.value * 100)));
    }

    function drawSense(rows, sensitivity, marks, heard) {
        for (const kind of KINDS) {
            const entry = rows[kind.name];
            if (sensitivity && performance.now() > entry.heldUntil) entry.value = sensitivity[kind.name];
            placeSense(entry);
            const mark = entry.row.querySelector(".sense-mark");
            const at = marks?.[kind.name];
            mark.hidden = at === undefined;
            if (at !== undefined) mark.style.left = `${(at * 100).toFixed(1)}%`;
            entry.row.classList.toggle("lit", heard === kind.name);
        }
    }

    const recordRows = senseRows($("rec-sensitivity"));
    const songRows = senseRows($("song-sensitivity"));

    /** A recording that plays: its parts under the waveform, where a tap adds a part to the key or leaves it out, and
     * its sensitivity in the dock. */
    function drawRecordingSong() {
        const recording = state?.recording;
        $("parts-line").hidden = !recording;
        $("recording-section").hidden = !recording;
        if (!recording) return;
        drawParts($("parts-line"), recording.parts, false);
        drawSense(songRows, recording.sensitivity, null, null);
    }

    $("parts-line").addEventListener("click", (event) => {
        const parts = state?.recording?.parts;
        if (!parts?.duration) return;
        const box = $("parts-line").getBoundingClientRect();
        const at = Math.min(parts.duration - 0.01, Math.max(0, ((event.clientX - box.left) / box.width) * parts.duration));
        api("/api/mic", { action: "toggle", at }).then(() => refreshState()).catch(() => {});
    });
    $("record-mac").onclick = () => startRecording("mac");
    $("record-phone").onclick = () => startRecording("phone");
    $("rec-pause").onclick = pauseRecording;
    $("rec-stop").onclick = stopRecording;
    $("rec-cancel").onclick = cancelRecording;
    $("record-close").onclick = () => history.back();
    drawRecordRows();

    // MARK: Wiring

    // Opening the song that the Mac plays moves it to the phone, like a new one. A paused song moves on Play.
    $("now").onclick = () => {
        if (state?.mic) return openRecord();
        if (state?.playing) preferPhone();
        openSong();
    };
    $("close").onclick = () => (sheet ? closeSheet() : history.back());
    addEventListener("popstate", () => {
        if (recordOpen && history.state?.record !== true) return leaveRecord();
        if (open && history.state?.song !== true) closeSong();
        else if (!open && history.state?.files !== true && !$("files").hidden) {
            show("home");
            loadSongs();
        } else if (!open && history.state?.files === true && (history.state.dir ?? null) !== filesDir) {
            // Back from a folder to the one that holds it, at the place in the list that it was left at.
            filesDir = history.state.dir ?? null;
            $("files-search").value = "";
            loadFiles(history.state.scroll ?? 0);
        }
    });
    $("files-close").onclick = () => history.back();
    $("wide-step").addEventListener("click", (event) => {
        const button = event.target.closest("button[data-step]");
        if (button) setSpeed(speed + Number(button.dataset.step) / 100);
    });
    tempoSlider();
    dockHandle();
    ringGestures();
    $("speed-reset").onclick = () => setSpeed(1);
    $("key-reset").onclick = () => setKey(0, false);
    // The Mac applies the kept key, tempo and instruments to every song that starts after this one.
    for (const [id, name] of KEEPS) {
        $(id).onclick = () => {
            keeps = { ...keeps, [name]: !keeps[name] };
            drawKeeps();
            live({ [name]: keeps[name] });
        };
    }
    // Every instrument plays again, at 100%.
    $("play-all").onclick = () => {
        for (const s of STEMS) {
            if (Math.abs(volumeOf(s.name) - 1) < 0.001) continue;
            volumes[s.name] = 1;
            sendVolume(s.name);
        }
        setStems(new Set());
    };
    $("transcribe").onclick = transcribe;
    $("transcribe-pill").onclick = () => {
        transcribePill = false;
        drawTranscribePill();
    };
    $("link-form").onsubmit = playLink;
    // Return in the link field plays the link, as in a single-line field.
    $("link").addEventListener("keydown", (event) => {
        if (event.key !== "Enter") return;
        event.preventDefault();
        $("link-form").requestSubmit();
    });
    $("link").oninput = () => {
        clearFailures();
        $("link-play").disabled = !$("link").value.trim();
        readLinkSoon();
    };
    $("link-play").disabled = true;
    $("upload").onclick = chooseFile;
    $("upload-file").onchange = () => {
        const file = $("upload-file").files[0];
        if (!file) return;
        preferPhone();
        sendFile(file);
    };
    $("mac-files").onclick = openFiles;
    $("install-button").onclick = async () => {
        // Without the browser's dialog, the steps of Chrome's menu take the button's place.
        if (!installPrompt) {
            installSteps = true;
            return drawInstall();
        }
        // The event works once: a second prompt() on it throws.
        const prompt = installPrompt;
        installPrompt = null;
        try {
            await prompt.prompt();
            const { outcome } = await prompt.userChoice;
            report(`install: ${outcome}`, "info");
            if (outcome === "accepted") return hideInstall();
        } catch (error) {
            report(`install: ${error.message}`);
            installSteps = true;
        }
        drawInstall();
    };
    $("install-hide").onclick = hideInstall;
    $("files-search").oninput = () => {
        clearTimeout(filesTimer);
        filesTimer = setTimeout(loadFiles, 200);
    };
    $("out-mac").onclick = () => {
        showOutputMenu(false);
        pickOutput("mac");
    };
    $("out-phone").onclick = () => {
        showOutputMenu(false);
        $("output-button").classList.remove("failed");
        pickOutput("phone");
    };
    $("output-button").onclick = (event) => {
        event.stopPropagation();
        showOutputMenu($("output-menu").hidden);
    };
    document.addEventListener("pointerdown", (event) => {
        if (!$("output-menu").hidden && !event.target.closest("#output-menu, #output-button")) showOutputMenu(false);
    });
    loopButton();
    stepButton("mac-back", -1);
    stepButton("mac-forward", 1);
    $("save").onclick = save;
    recordButton();
    for (const id of ["names", "bar-names"]) slideSideways($(id));
    $("mac-play").onclick = () => {
        if (!state) return;
        if (stopStartingOver(true)) return;
        if (!state.playing) preferPhone();
        setPlaying(!state.playing);
    };
    // The playhead moves on every frame while the song view shows; the bars draw again only when one changes colour.
    // The frames stop with the song view, so that Home doesn't keep the phone drawing.
    let framing = false;
    function startFrames() {
        if (framing) return;
        framing = true;
        const frame = () => {
            if (!open) {
                framing = false;
                return;
            }
            if (document.visibilityState === "visible") tick();
            requestAnimationFrame(frame);
        };
        requestAnimationFrame(frame);
    }
    setInterval(() => { if (open && document.visibilityState === "visible") drawTransport(); }, 500);
    // The record stays above the closed dock, whose height changes with the waveforms of the instruments.
    new ResizeObserver(() => {
        measureDock();
        drawTranscribeArt();
    }).observe($("dock"));
    $("song").addEventListener("transitionend", (event) => {
        if (event.target === $("song") && event.propertyName === "--open") measureDock();
    });

    // The song view's symbols are fetched while the home view shows, so that its icons are there when a song opens.
    for (const name of [...STEMS.map((s) => s.symbol), "chevron.left", "chevron.right", "play.fill", "pause.fill", "macbook", "iphone", "music.note", "minus", "plus", "gobackward.5", "goforward.5", "repeat", "checkmark", "exclamationmark.triangle.fill", "square.and.arrow.up", "arrow.counterclockwise", "mic.fill", "stop.fill", "trash", ...KINDS.map((k) => k.symbol)]) {
        new Image().src = `/api/symbol/${name}`;
    }

    // A reload keeps the history entry of the view that was open, and the page always starts on the home view.
    if (history.state !== null) history.replaceState(null, "");
    loadSongs();
    refreshState();
    // A locked phone that plays the Mac's sound keeps asking too, so that its lock screen shows the next song.
    setInterval(() => { if ((document.visibilityState === "visible" || output === "phone") && !stateWaiting) refreshState(); }, 1500);
    document.addEventListener("visibilitychange", () => {
        if (document.visibilityState !== "visible") return;
        refreshState();
        // Songs played on the Mac while the page was away show in Recents when it comes back.
        if (!$("home").hidden) loadSongs();
    });
})();
