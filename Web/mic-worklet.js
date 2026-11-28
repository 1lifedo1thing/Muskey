// The phone's microphone for a recording on the Mac: each block of samples, mixed to one channel, goes to the page,
// which sends them to the Mac a quarter second at a time.
class MuskeyMic extends AudioWorkletProcessor {
    process(inputs) {
        const input = inputs[0];
        if (input && input.length && input[0].length) {
            const mono = new Float32Array(input[0].length);
            for (const channel of input) for (let i = 0; i < mono.length; i++) mono[i] += channel[i] / input.length;
            this.port.postMessage(mono, [mono.buffer]);
        }
        return true;
    }
}
registerProcessor("muskey-mic", MuskeyMic);
