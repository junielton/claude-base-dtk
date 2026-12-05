// Stops the tests when a file that feeds the finance import is not the version finance signed off.
// contract.json comes with the release of this package. Finance publishes a new one.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';

const { files } = JSON.parse(readFileSync(new URL('./contract.json', import.meta.url), 'utf8'));
for (const [path, signed] of Object.entries(files)) {
  const found = createHash('sha256').update(readFileSync(path)).digest('hex');
  if (found !== signed) {
    throw new Error(`${path} is not the version finance signed off (shop-contract 3.2.0)`);
  }
}
