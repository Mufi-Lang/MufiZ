import WASI from "./wasi/wasi.js";
import { ConsoleStdout, File, OpenFile, PreopenDirectory } from "./wasi/fs_mem.js";

const encoder = new TextEncoder();
const outputLimit = 64 * 1024;

function capture() {
    const decoder = new TextDecoder();
    let text = "";
    let size = 0;
    let truncated = false;
    return {
        device: new ConsoleStdout((bytes) => {
            const chunk = bytes.subarray(0, outputLimit - size);
            size += chunk.length;
            truncated ||= chunk.length < bytes.length;
            text += decoder.decode(chunk, { stream: true });
        }),
        read: () => text + decoder.decode() + (truncated ? "\n[Output truncated]\n" : ""),
    };
}

async function run(module, args, files = []) {
    const stdout = capture();
    const stderr = capture();
    const wasi = new WASI(["mufiz", ...args], [], [
        new OpenFile(new File(new Uint8Array())),
        stdout.device,
        stderr.device,
        new PreopenDirectory(".", files),
    ]);
    const instance = await WebAssembly.instantiate(module, {
        wasi_snapshot_preview1: wasi.wasiImport,
    });
    const code = wasi.start(instance);
    return { code, stdout: stdout.read(), stderr: stderr.read() };
}

export async function loadCompiler(url, version) {
    const response = await fetch(url);
    if (!response.ok) throw new Error(`MufiZ ${version} WASM is unavailable (HTTP ${response.status}).`);
    const module = await WebAssembly.compile(await response.arrayBuffer());
    const result = await run(module, ["--version"]);
    const actual = (result.stdout + result.stderr).match(/MufiZ v([^\s]+)/)?.[1];
    if (result.code !== 0 || actual !== version) {
        throw new Error(`Expected MufiZ ${version}, got ${actual || "an unknown version"}.`);
    }
    return module;
}

export function runExample(module, source) {
    const file = new File(encoder.encode(source));
    return run(module, ["example.mufi"], [["example.mufi", file]]);
}

self.onmessage = async ({ data }) => {
    try {
        const module = data.module || await loadCompiler(data.url, data.version);
        self.postMessage({ module, result: await runExample(module, data.source) });
    } catch (error) {
        self.postMessage({ error: error.message || String(error) });
    }
};
