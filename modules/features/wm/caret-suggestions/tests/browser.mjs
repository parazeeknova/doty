import fs from "node:fs";
const directory = process.argv[2];
const code = process.argv[3];
const [port] = fs
  .readFileSync(directory + "/DevToolsActivePort", "utf8")
  .split("\n");
const targets = await fetch("http://127.0.0.1:" + port + "/json").then((res) =>
  res.json(),
);
const target = targets.find((x) => x.url.endsWith("/browser.html"));
if (!target) throw new Error("fixture page missing");
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((resolve, reject) => {
  ws.addEventListener("open", resolve, { once: true });
  ws.addEventListener("error", reject, { once: true });
});
ws.send(
  JSON.stringify({
    id: 1,
    method: "Runtime.evaluate",
    params: { expression: code, returnByValue: true },
  }),
);
const result = await new Promise((resolve) => {
  ws.addEventListener("message", ({ data }) => {
    const message = JSON.parse(data);
    if (message.id === 1) resolve(message.result);
  });
});
ws.close();
if (result.exceptionDetails)
  throw new Error(JSON.stringify(result.exceptionDetails));
console.log(JSON.stringify(result.result.value));
