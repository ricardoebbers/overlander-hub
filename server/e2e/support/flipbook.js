// Step-by-step "flipbook" of a journey, shown animated in PR comments without
// any video tooling: each step is a viewport screenshot (CSS pixels, so every
// frame of a project has the same size), and build() stitches a directory of
// PNG frames into one animated PNG (APNG) by re-wrapping their chunks.
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');

const ARTIFACTS = path.join(__dirname, '..', 'artifacts');

// ── Recording ──────────────────────────────────────────────────────────

const claimed = new Set();

function flipbook(page, testInfo, journey) {
  const dir = path.join(ARTIFACTS, 'frames', `${testInfo.project.name}-${journey}`);
  // Two tests with one journey name would overwrite each other's frames.
  if (claimed.has(dir)) throw new Error(`flipbook journey "${journey}" is already used in ${testInfo.project.name}`);
  claimed.add(dir);
  fs.rmSync(dir, { recursive: true, force: true });
  fs.mkdirSync(dir, { recursive: true });
  let count = 0;
  return {
    async step(label, target = page) {
      count += 1;
      const file = path.join(dir, `${String(count).padStart(2, '0')}-${label}.png`);
      await target.screenshot({ path: file, scale: 'css', animations: 'disabled' });
    },
  };
}

// ── Assembly (APNG) ────────────────────────────────────────────────────

const SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const STEP_MS = 1400;
const LAST_MS = 3000;

function readChunks(buffer) {
  if (!buffer.subarray(0, 8).equals(SIGNATURE)) throw new Error('not a PNG');
  const chunks = [];
  for (let at = 8; at < buffer.length; ) {
    const length = buffer.readUInt32BE(at);
    const type = buffer.toString('latin1', at + 4, at + 8);
    chunks.push({ type, data: buffer.subarray(at + 8, at + 8 + length) });
    at += 12 + length;
  }
  return chunks;
}

function chunk(type, data) {
  const head = Buffer.alloc(8);
  head.writeUInt32BE(data.length, 0);
  head.write(type, 4, 'latin1');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(zlib.crc32(Buffer.concat([head.subarray(4), data])) >>> 0, 0);
  return Buffer.concat([head, data, crc]);
}

function frameControl(sequence, ihdr, delayMs) {
  const data = Buffer.alloc(26);
  data.writeUInt32BE(sequence, 0);
  ihdr.copy(data, 4, 0, 8); // width and height
  data.writeUInt32BE(0, 12); // x offset
  data.writeUInt32BE(0, 16); // y offset
  data.writeUInt16BE(delayMs, 20);
  data.writeUInt16BE(1000, 22);
  data.writeUInt8(0, 24); // dispose: none
  data.writeUInt8(0, 25); // blend: source
  return chunk('fcTL', data);
}

// Frames must share width, height, bit depth and color type, and be truecolor
// (with or without alpha): only IHDR and IDAT are carried over, so palette
// images would lose their PLTE. Anything else fails loudly instead of
// publishing a broken or silently shortened flipbook.
function build(frameFiles, outFile) {
  const frames = frameFiles.map((file) => {
    const chunks = readChunks(fs.readFileSync(file));
    return {
      file,
      ihdr: chunks.find((c) => c.type === 'IHDR').data,
      idat: chunks.filter((c) => c.type === 'IDAT').map((c) => c.data),
    };
  });
  const first = frames[0];
  const colorType = first.ihdr.readUInt8(9);
  if (colorType !== 2 && colorType !== 6) throw new Error(`${first.file}: color type ${colorType} is not truecolor`);
  const odd = frames.find((f) => !f.ihdr.equals(first.ihdr));
  if (odd) throw new Error(`${odd.file}: size or format differs from ${first.file}`);
  const usable = frames;

  const actl = Buffer.alloc(8);
  actl.writeUInt32BE(usable.length, 0);
  actl.writeUInt32BE(0, 4); // loop forever

  const parts = [SIGNATURE, chunk('IHDR', first.ihdr), chunk('acTL', actl)];
  let sequence = 0;
  usable.forEach((frame, index) => {
    const delay = index === usable.length - 1 ? LAST_MS : STEP_MS;
    parts.push(frameControl(sequence++, first.ihdr, delay));
    for (const data of frame.idat) {
      if (index === 0) {
        parts.push(chunk('IDAT', data));
      } else {
        const seq = Buffer.alloc(4);
        seq.writeUInt32BE(sequence++, 0);
        parts.push(chunk('fdAT', Buffer.concat([seq, data])));
      }
    }
  });
  parts.push(chunk('IEND', Buffer.alloc(0)));
  fs.writeFileSync(outFile, Buffer.concat(parts));
  return { frames: usable.length };
}

// `node support/flipbook.js`: one APNG per recorded journey.
function buildAll() {
  const framesRoot = path.join(ARTIFACTS, 'frames');
  const outDir = path.join(ARTIFACTS, 'flipbooks');
  if (!fs.existsSync(framesRoot)) return console.log('no frames recorded');
  fs.mkdirSync(outDir, { recursive: true });
  for (const journey of fs.readdirSync(framesRoot).sort()) {
    const dir = path.join(framesRoot, journey);
    const files = fs.readdirSync(dir).filter((f) => f.endsWith('.png')).sort().map((f) => path.join(dir, f));
    if (files.length === 0) continue;
    const out = path.join(outDir, `${journey}.png`);
    const { frames } = build(files, out);
    const kb = Math.round(fs.statSync(out).size / 1024);
    console.log(`${journey}: ${frames} frames, ${kb} KB`);
  }
}

if (require.main === module) {
  try {
    buildAll();
  } catch (error) {
    console.error(error.message);
    process.exit(1);
  }
}

module.exports = { flipbook, build };
