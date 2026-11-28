import { BadRequestException } from '@nestjs/common';
import Ajv2020 from 'ajv/dist/2020';
import addFormats from 'ajv-formats';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

const schema = JSON.parse(readFileSync(resolve(__dirname, '../../docs/healthbridge-v2.schema.json'), 'utf8'));
export const metrics: string[] = schema.properties.selectedMetrics.items.enum;
const ajv = new Ajv2020();
addFormats(ajv);
const valid = ajv.compile(schema);
const dateValid = ajv.compile({ type: 'string', format: 'date-time' });
export const uuidValid = ajv.compile({ type: 'string', format: 'uuid' });
export function date(value: unknown): Date {
  if (!dateValid(value) || !Number.isFinite(Date.parse(value as string))) throw new BadRequestException('Invalid RFC3339 timestamp');
  return new Date(value as string);
}
export interface HealthRecord {
  id: string; metric: string; startDate: string; endDate: string;
  sourceName: string; sourceBundleIdentifier: string;
  value?: number; unit?: string; category?: string; categoryCode?: number;
  workoutDurationSeconds?: number; details?: Record<string, unknown>;
}
export interface ExportV2 {
  schemaVersion: 2; exportedAt: string; rangeStart: string; rangeEndExclusive: string;
  timeZone: string; selectedMetrics: string[]; records: HealthRecord[]; readIssues?: Record<string,string>;
}
export function parseExport(body: unknown): ExportV2 {
  if (!valid(body)) throw new BadRequestException('Invalid HealthBridge v2 payload');
  const batch = body as ExportV2;
  if (date(batch.rangeStart) >= date(batch.rangeEndExclusive)) throw new BadRequestException('Invalid export range');
  const selected = new Set(batch.selectedMetrics);
  const ids = new Set<string>();
  if (!selected.size || selected.size !== batch.selectedMetrics.length) throw new BadRequestException('Invalid selected metrics');
  let points = 0;
  for (const record of batch.records) {
    const id = record.id.toLowerCase();
    if (ids.has(id) || !selected.has(record.metric) || date(record.startDate) > date(record.endDate)) throw new BadRequestException('Invalid or duplicate record');
    ids.add(id);
    const {details, ...preview} = record;
    if (Buffer.byteLength(JSON.stringify(preview)) > 16384) throw new BadRequestException('Record metadata too large');
    const series = details?.points;
    if (Array.isArray(series)) points += series.length;
  }
  if (points > 200_000) throw new BadRequestException('Too many detail points');
  if (Object.keys(batch.readIssues ?? {}).some(m => !selected.has(m))) throw new BadRequestException('Invalid read issue metric');
  return batch;
}
