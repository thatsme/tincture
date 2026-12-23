# PDFium and pikepdf under Python, and pdf.js under Node, for the scripts that
# read the example PDFs back. scripts/compose.yaml builds and runs it; the
# build context is scripts/.
FROM node:24-trixie-slim@sha256:fc3d17e5f2086c620cceb5410af6a7b1e44e6e3079865fbd991101784c896fe6 AS node
WORKDIR /pdfjs
COPY viewer_pdfjs/package.json viewer_pdfjs/package-lock.json ./
RUN npm ci

FROM python:3.14-slim-trixie@sha256:f184ac0582d6fbb935f7398493e0e2dc0a378afb0ee0ce9fe9cf42529e419f76

# ua_check.py --calibrate reads the examples at earlier commits. The mounted
# repository belongs to another user, which git refuses unless told otherwise.
RUN apt-get update \
  && apt-get install -y --no-install-recommends git \
  && rm -rf /var/lib/apt/lists/* \
  && git config --system --add safe.directory /w

RUN pip install --no-cache-dir pypdfium2==5.14.0 pikepdf==10.17.0 pillow==13.0.0 pyphen==0.19.0

# At the root, where Node looks last when it resolves a package.
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /pdfjs/node_modules /node_modules

ENTRYPOINT ["python", "-I"]
