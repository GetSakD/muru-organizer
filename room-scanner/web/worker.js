import { run } from "./build.js";
onmessage = async e => {
  try { postMessage({ done: await run(e.data, m => postMessage(m)) }); }
  catch (error) { postMessage({ error: String(error?.message ?? error) }); }
};
postMessage({ ready: true });
