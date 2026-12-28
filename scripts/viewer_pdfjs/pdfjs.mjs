// pdf.js, the engine of Firefox, for scripts/viewer_check.py, which drives it
// and checks the bytes it saves, and for scripts/text_check.py, which checks
// the text it reads.
//
//   node scripts/viewer_pdfjs/pdfjs.mjs render IN.pdf OUT.png
//   node scripts/viewer_pdfjs/pdfjs.mjs fill IN.pdf OUT.pdf NAME=VALUE [...]
//   node scripts/viewer_pdfjs/pdfjs.mjs text IN.pdf [...]
//   node scripts/viewer_pdfjs/pdfjs.mjs places IN.pdf
//
// render draws page 1 with annotations, from their appearance streams unless
// pdf.js decides to regenerate them. fill sets field values the way the
// viewer's form layer does (annotationStorage) and saves, which is when
// pdf.js writes a new appearance. Values may use \uXXXX escapes.
// text prints a JSON object: for each file, the text of each page, with the
// characters as the file maps them rather than normalised.
// places prints a JSON list for page 1: each piece of text, the x and y where it
// starts, and its width, for scripts/measured_width_check.py.
import fs from "node:fs";
import { createRequire } from "node:module";
import { getDocument, AnnotationMode, version } from "pdfjs-dist/legacy/build/pdf.mjs";

const require = createRequire(import.meta.url);
const packageDir = require.resolve("pdfjs-dist/package.json").replace(/package\.json$/, "");
const options = {
  cMapUrl: packageDir + "cmaps/",
  cMapPacked: true,
  standardFontDataUrl: packageDir + "standard_fonts/",
  verbosity: 0,
};

const open = (path) =>
  getDocument({ data: new Uint8Array(fs.readFileSync(path)), ...options }).promise;

async function render(input, output) {
  const doc = await open(input);
  const page = await doc.getPage(1);
  const viewport = page.getViewport({ scale: 2 });
  const canvas = doc.canvasFactory.create(viewport.width, viewport.height);

  await page.render({
    canvasContext: canvas.context,
    canvas: canvas.canvas,
    viewport,
    annotationMode: AnnotationMode.ENABLE,
  }).promise;

  fs.writeFileSync(output, canvas.canvas.toBuffer("image/png"));
}

async function fill(input, output, pairs) {
  const wanted = Object.fromEntries(
    pairs.map((pair) => {
      const at = pair.indexOf("=");
      const value = pair
        .slice(at + 1)
        .replace(/\\u([0-9a-fA-F]{4})/g, (_, hex) => String.fromCharCode(parseInt(hex, 16)));
      return [pair.slice(0, at), value];
    })
  );

  const doc = await open(input);
  const page = await doc.getPage(1);
  const filled = [];

  for (const annotation of await page.getAnnotations()) {
    if (annotation.subtype === "Widget" && annotation.fieldName in wanted) {
      doc.annotationStorage.setValue(annotation.id, { value: wanted[annotation.fieldName] });
      filled.push(annotation.fieldName);
    }
  }

  fs.writeFileSync(output, await doc.saveDocument());
  console.log(JSON.stringify({ filled }));
}

async function text(inputs) {
  const files = {};

  for (const input of inputs) {
    const doc = await open(input);
    files[input] = [];

    for (let number = 1; number <= doc.numPages; number++) {
      const page = await doc.getPage(number);
      const { items } = await page.getTextContent({ disableNormalization: true });
      files[input].push(items.map(({ str, hasEOL }) => str + (hasEOL ? "\n" : "")).join(""));
    }
  }

  console.log(JSON.stringify(files));
}

async function places(input) {
  const page = await (await open(input)).getPage(1);
  const { items } = await page.getTextContent({ disableNormalization: true });
  const pieces = items.map(({ str, transform, width }) => [str, transform[4], transform[5], width]);
  console.log(JSON.stringify(pieces));
}

const [command, ...args] = process.argv.slice(2);

if (command === "version") console.log(version);
else if (command === "render") await render(args[0], args[1]);
else if (command === "fill") await fill(args[0], args[1], args.slice(2));
else if (command === "text") await text(args);
else if (command === "places") await places(args[0]);
else {
  console.error("usage: pdfjs.mjs version | render IN OUT | fill IN OUT NAME=VALUE... | text IN... | places IN");
  process.exit(2);
}
