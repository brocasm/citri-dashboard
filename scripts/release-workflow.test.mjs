import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Static validation of the release workflow's RubyGems push step (mock
// validation: no network, no real `gem push` is ever performed here).
const release = readFileSync(new URL('../.gitea/workflows/release.yml', import.meta.url), 'utf8');
const ci = readFileSync(new URL('../.gitea/workflows/ci.yml', import.meta.url), 'utf8');

const PUSH_STEP = '- name: push gem to RubyGems';

test('release workflow has a "push gem to RubyGems" step after "publish releases"', () => {
  const pushIdx = release.indexOf(PUSH_STEP);
  const publishIdx = release.indexOf('- name: publish releases');
  assert.ok(pushIdx !== -1, 'release.yml missing the "push gem to RubyGems" step');
  assert.ok(publishIdx !== -1, 'release.yml missing the "publish releases" step');
  assert.ok(pushIdx > publishIdx, 'RubyGems push must run after the release assets are published');
});

test('push step takes the token only via env from the Gitea secret', () => {
  const step = release.slice(release.indexOf(PUSH_STEP));
  assert.match(step, /RUBYGEMS_TOKEN:\s*\$\{\{\s*secrets\.RUBYGEMS_TOKEN\s*\}\}/);
});

test('push line uses GEM_HOST_API_KEY and the built gem path', () => {
  assert.ok(
    release.includes('GEM_HOST_API_KEY="$RUBYGEMS_TOKEN" gem push release-assets/citri-server.gem'),
    'release.yml must push via GEM_HOST_API_KEY="$RUBYGEMS_TOKEN" gem push release-assets/citri-server.gem'
  );
});

test('token is never passed as an argument, echoed, or written to a credentials file', () => {
  const step = release.slice(release.indexOf(PUSH_STEP));
  assert.ok(!step.includes('--key'), 'token must not be passed as --key');
  assert.ok(!/echo[^\n]*RUBYGEMS_TOKEN/.test(step), 'token must not be echoed');
  assert.ok(!step.includes('.gem/credentials'), 'no ~/.gem/credentials usage');
  assert.ok(!step.includes('http://'), 'no plain http in the push step');
  // No URL may embed the token.
  for (const line of step.split('\n')) {
    if (line.includes('http') && line.includes('RUBYGEMS_TOKEN') && !line.includes('GEM_HOST_API_KEY=')) {
      assert.fail(`token must not appear in a URL: ${line.trim()}`);
    }
  }
});

test('idempotency check queries the RubyGems versions endpoint', () => {
  assert.ok(
    release.includes('https://rubygems.org/api/v1/versions/citri-server.json'),
    'idempotency check must reference the versions endpoint'
  );
});

test('push runs inside an ephemeral ruby:3.3 container, never on the runner host', () => {
  const step = release.slice(release.indexOf(PUSH_STEP));
  assert.match(step, /docker run -i --rm[\s\S]*ruby:3\.3/);
  // gem push may only appear inside the container script (after the docker
  // invocation), never as a host-side command.
  const containerStart = step.indexOf('ruby:3.3 bash -c');
  assert.ok(containerStart !== -1, 'push step must run the container script');
  const hostPart = step.slice(0, containerStart);
  assert.ok(!/\bgem push\b/.test(hostPart), 'gem push must not run on the runner host');
  assert.ok(step.includes('gem push'), 'container script must run gem push');
});

test('ci.yml runs the release-workflow static test', () => {
  assert.ok(ci.includes('scripts/release-workflow.test.mjs'), 'ci.yml must invoke release-workflow.test.mjs');
});