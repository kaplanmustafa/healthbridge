import { ForbiddenException } from '@nestjs/common';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { isDeepStrictEqual } from 'node:util';

export function previewMode(): boolean {
  const flag = process.env.HEALTHBRIDGE_PREVIEW_ONLY;
  if (flag !== undefined && flag !== 'true' && flag !== 'false') throw new Error('Invalid preview mode');
  const preview = flag === 'true';
  // This deployment template is a synthetic-only public preview, not a health-data host.
  if (process.env.RENDER === 'true' && !preview) throw new Error('Render deployment requires synthetic preview mode');
  return preview;
}
export function requireSyntheticFixture(body: unknown): void {
  if (!previewMode()) return;
  const fixture: unknown = JSON.parse(readFileSync(resolve(__dirname, '../../docs/example-export-v2.json'), 'utf8'));
  if (!isDeepStrictEqual(body, fixture)) {
    throw new ForbiddenException('Preview accepts only the repository synthetic fixture');
  }
}
