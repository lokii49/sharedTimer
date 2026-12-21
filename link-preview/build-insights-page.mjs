// Turns src/insights.html into src/insights-page.js, a JS string module the Worker
// imports (Node's test runner can't import .html). Run after editing the page:
//   node link-preview/build-insights-page.mjs
// test.mjs fails if the two are out of step.
import { readFileSync, writeFileSync } from "node:fs";

export const pageModule = (html) => `// Generated from insights.html by build-insights-page.mjs. Don't edit by hand.\nexport default ${JSON.stringify(html)};\n`;

if (import.meta.url === `file://${process.argv[1]}`) {
  const html = readFileSync(new URL("./src/insights.html", import.meta.url), "utf8");
  writeFileSync(new URL("./src/insights-page.js", import.meta.url), pageModule(html));
  console.log("Wrote src/insights-page.js");
}
