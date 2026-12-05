import * as fs from 'fs';
import * as path from 'path';

/*
 * Task 24 fix round 1 (I1): every Kafka topic an app consumes (@MessagePattern) must be pre-created by kafka-init in
 * docker/docker-compose.yml ("Update this list when you add a new @MessagePattern"). A consumer that subscribes to a
 * topic the broker does not have yet can stop the app from starting (seen with CASE-ACCESS-CHANGED in Task 24 Part C).
 * Patterns are read from the sources: a string literal, or an identifier exported as a string constant somewhere
 * under apps/ or libs/ (CASE_ACCESS_CHANGED_TOPIC).
 */

const REPO = path.resolve(__dirname, '..', '..', '..');

function sources(dir: string, out: string[] = []): string[] {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === 'node_modules' || entry.name === 'dist') continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) sources(full, out);
    else if (entry.name.endsWith('.ts') && !entry.name.endsWith('.spec.ts')) out.push(full);
  }
  return out;
}

const files = [...sources(path.join(REPO, 'apps')), ...sources(path.join(REPO, 'libs'))].map((f) => fs.readFileSync(f, 'utf8'));

function constantValue(name: string): string | undefined {
  const re = new RegExp(`export const ${name}\\s*=\\s*['"]([^'"]+)['"]`);
  for (const text of files) {
    const m = re.exec(text);
    if (m) return m[1];
  }
  return undefined;
}

function consumedTopics(): Map<string, string> {
  const topics = new Map<string, string>();
  for (const text of files) {
    for (const m of text.matchAll(/@MessagePattern\(\s*(?:'([^']+)'|"([^"]+)"|([A-Z_][A-Z0-9_]*))\s*\)/g)) {
      const topic = m[1] ?? m[2] ?? constantValue(m[3]);
      topics.set(m[0], topic ?? `<unresolved ${m[3]}>`);
    }
  }
  return topics;
}

function kafkaInitTopics(): string[] {
  const compose = fs.readFileSync(path.join(REPO, 'docker', 'docker-compose.yml'), 'utf8');
  const m = /TOPICS="([^"]*)"/.exec(compose);
  if (!m) throw new Error('no TOPICS list in docker/docker-compose.yml');
  return m[1].split(/\s+/).filter(Boolean);
}

describe('Kafka topics: every consumed topic is pre-created by kafka-init (Task 24 fix round 1, I1)', () => {
  it('reads the consumed topics, the constant ones included', () => {
    const topics = new Set(consumedTopics().values());
    expect(topics).toContain('LOGIN-VERIFY');
    expect(topics).toContain('CASE-ACCESS-CHANGED');
    expect(topics).toContain('private-groups-changed');
    expect([...topics].filter((t) => t.startsWith('<unresolved'))).toEqual([]);
  });

  it('docker/docker-compose.yml kafka-init creates each of them', () => {
    const created = new Set(kafkaInitTopics());
    const missing = [...new Set(consumedTopics().values())].filter((t) => !created.has(t)).sort();
    expect(missing).toEqual([]);
  });
});
