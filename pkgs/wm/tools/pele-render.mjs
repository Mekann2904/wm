import { readFileSync, writeFileSync } from "node:fs";
import { render } from "pele";

const [input, output] = process.argv.slice(2);

if (!input) {
  console.error("usage: pele-render <diagram.mmd|-> [<out.svg|->]");
  process.exit(2);
}

const source = input === "-" ? readFileSync(0, "utf8") : readFileSync(input, "utf8");

try {
  const { svg } = render(source, { fontFamily: "Helvetica, Arial, sans-serif", fontSize: 14, maxWidth: 1200 });
  const painted = svg.replace(/^<svg\b[^>]*>/, (open) => `${open}<rect width="100%" height="100%" fill="#ffffff"/>`);
  if (!output || output === "-") {
    process.stdout.write(painted);
  } else {
    writeFileSync(output, painted);
  }
} catch (error) {
  const where = error && typeof error.line === "number" && error.line > 0 ? ` at line ${error.line}, column ${error.column}` : "";
  console.error(`${error && error.code ? error.code + ": " : ""}${error && error.message ? error.message : error}${where}`);
  process.exit(1);
}
