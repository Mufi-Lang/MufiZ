const config = document.querySelector("meta[name='mufiz-docs-compiler']");
let compiler;

for (const code of document.querySelectorAll(".doc-markdown pre > code.language-mufi")) {
    const block = code.parentElement;
    const button = document.createElement("button");
    button.className = "example-run";
    button.type = "button";
    button.textContent = "Run";
    button.title = `Run with MufiZ ${config.dataset.version}`;
    const output = document.createElement("pre");
    output.className = "example-output";
    output.hidden = true;
    output.setAttribute("aria-live", "polite");
    block.before(button);
    block.after(output);

    button.addEventListener("click", () => {
        output.hidden = false;
        if (location.protocol === "file:") {
            output.textContent = "Serve the documentation over HTTP to run examples.";
            return;
        }
        let worker;
        try {
            worker = new Worker(new URL("./example-worker.js", import.meta.url), { type: "module" });
        } catch (error) {
            output.textContent = error.message || "Could not start the example runner.";
            return;
        }
        button.disabled = true;
        output.textContent = "Running…";
        const timeout = setTimeout(() => finish("Example timed out."), 15000);
        function finish(message) {
            clearTimeout(timeout);
            worker.terminate();
            button.disabled = false;
            output.textContent = message;
        }
        worker.onerror = () => finish("Could not start the example runner. Serve the docs over HTTP.");
        worker.onmessage = ({ data }) => {
            if (data.error) return finish(data.error);
            compiler = data.module;
            const { code, stdout, stderr } = data.result;
            const text = stdout + (stdout && stderr && !stdout.endsWith("\n") ? "\n" : "") + stderr;
            finish(code ? `${text}\nExited with status ${code}.` : text || "Finished with no output.");
        };
        worker.postMessage({
            module: compiler,
            url: new URL(config.content, document.baseURI).href,
            version: config.dataset.version,
            source: code.textContent,
        });
    });
}
