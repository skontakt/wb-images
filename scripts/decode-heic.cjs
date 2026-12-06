const fs = require('node:fs/promises');
const convert = require('heic-convert');
const sharp = require('sharp');

(async () => {
  const [input, output, size] = process.argv.slice(2);
  const buffer = await convert({ buffer: await fs.readFile(input), format: 'PNG' });
  await sharp(Buffer.from(buffer)).resize({ width: Number(size), height: Number(size), fit: 'inside' }).png().toFile(output);
})().catch(error => { console.error(error.message); process.exitCode = 1; });
