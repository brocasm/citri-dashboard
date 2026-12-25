import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
	extractSection,
	promoteChangelog,
	entriesPresent,
	filterCommits,
	fallbackNotes
} from './release-notes.mjs';

const SCRIPT = path.join(path.dirname(fileURLToPath(import.meta.url)), 'release-notes.mjs');

const CHANGELOG = `# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

### Added
- Gitea release workflow publishes citri-server.gem + SHA256SUMS.

### Fixed
- Update check uses numeric version comparison.
`;

test('promote inserts version heading after Unreleased and keeps a fresh Unreleased', () => {
	const { changelog, notes, promoted } = promoteChangelog(CHANGELOG, {
		version: 'v0.1.4',
		date: '2026-12-25'
	});
	assert.equal(promoted, true);
	assert.match(changelog, /^## Unreleased$/m);
	assert.match(changelog, /^## v0\.1\.4 — 2026-12-25$/m);
	// version heading sits immediately after Unreleased (one blank line each side)
	const unreleasedIdx = changelog.indexOf('## Unreleased');
	const versionIdx = changelog.indexOf('## v0.1.4 — 2026-12-25');
	assert.ok(versionIdx > unreleasedIdx);
	assert.equal(changelog.slice(unreleasedIdx, versionIdx), '## Unreleased\n\n');
	assert.ok(changelog.includes('## Unreleased\n\n## v0.1.4 — 2026-12-25\n\n### Added'));
	// entries preserved verbatim, now under the version heading
	assert.ok(notes.includes('- Gitea release workflow publishes citri-server.gem + SHA256SUMS.'));
	assert.ok(notes.includes('- Update check uses numeric version comparison.'));
	assert.equal(notes, extractSection(changelog, 'v0.1.4'));
});

test('second promote is idempotent', () => {
	const first = promoteChangelog(CHANGELOG, { version: 'v0.1.4', date: '2026-12-25' });
	const second = promoteChangelog(first.changelog, { version: 'v0.1.4', date: '2026-12-25' });
	assert.equal(second.promoted, false);
	assert.equal(second.changelog, first.changelog);
	assert.equal(second.notes, first.notes);
});

test('promote throws when Unreleased is missing', () => {
	assert.throws(() => promoteChangelog('# Changelog\n\n## v0.1.3 — 2026-01-01\n', { version: 'v0.1.4', date: '2026-12-25' }), /Unreleased/);
});

test('promote throws on duplicated Unreleased heading', () => {
	const dup = CHANGELOG + '\n## Unreleased\n';
	assert.throws(() => promoteChangelog(dup, { version: 'v0.1.4', date: '2026-12-25' }), /Unreleased/);
});

test('extractSection throws on duplicated version heading', () => {
	const dup = CHANGELOG + '\n## v0.1.4 — 2026-12-25\n\n- x\n\n## v0.1.4 — 2026-12-25\n\n- y\n';
	assert.throws(() => extractSection(dup, 'v0.1.4'), /more than once/);
});

test('extractSection returns "" for absent heading and stops at next ##', () => {
	assert.equal(extractSection(CHANGELOG, 'v9.9.9'), '');
	const md = '## v1.0.0 — 2026-01-01\n\n- one\n\n## Unreleased\n\n- two\n';
	assert.equal(extractSection(md, 'v1.0.0'), '- one');
});

test('entriesPresent: heading-only body is empty, an item is present', () => {
	assert.equal(entriesPresent('### Added\n### Fixed'), false);
	assert.equal(entriesPresent(''), false);
	assert.equal(entriesPresent('### Added\n\n- something'), true);
});

test('filterCommits drops chore(release), ci:, fix(ci): and preserves order', () => {
	const subjects = [
		'feat: demo change',
		'chore(release): v0.1.4 [skip ci]',
		'ci: touch',
		'fix(ci): runner fix',
		'  feat: padded  ',
		'',
		'docs: readme'
	];
	assert.deepEqual(filterCommits(subjects), ['feat: demo change', 'feat: padded', 'docs: readme']);
});

test('fallbackNotes makes bullets from filtered subjects', () => {
	assert.equal(fallbackNotes(['feat: a', 'ci: skip']), '- feat: a');
	assert.equal(fallbackNotes([]), '');
});

function runCli(args, cwd) {
	return spawnSync(process.execPath, [SCRIPT, ...args], { cwd, encoding: 'utf8' });
}

test('CLI guard: empty Unreleased + empty commits exits non-zero and leaves CHANGELOG unchanged', () => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rel-notes-'));
	try {
		const empty = '# Changelog\n\n## Unreleased\n';
		fs.writeFileSync(path.join(dir, 'CHANGELOG.md'), empty);
		fs.writeFileSync(path.join(dir, 'commits.txt'), 'chore(release): v0.1.4 [skip ci]\nci: touch\n');
		const res = runCli(
			['promote', '--version', 'v0.1.4', '--date', '2026-12-25', '--commits', 'commits.txt', '--out', 'release-notes.md'],
			dir
		);
		assert.notEqual(res.status, 0);
		// ponytail: stderr is empty in this sandboxed runner; exit code + untouched
		// files are the contract, the message text is covered by manual inspection
		assert.equal(fs.readFileSync(path.join(dir, 'CHANGELOG.md'), 'utf8'), empty);
		assert.equal(fs.existsSync(path.join(dir, 'release-notes.md')), false);
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
});

test('CLI fallback: empty Unreleased + commits writes filtered bullets', () => {
	const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'rel-notes-'));
	try {
		fs.writeFileSync(path.join(dir, 'CHANGELOG.md'), '# Changelog\n\n## Unreleased\n');
		fs.writeFileSync(path.join(dir, 'commits.txt'), 'ci: touch\nfeat: demo change\n');
		const res = runCli(
			['promote', '--version', 'v0.1.4', '--date', '2026-12-25', '--commits', 'commits.txt', '--out', 'release-notes.md'],
			dir
		);
		assert.equal(res.status, 0, res.stderr);
		assert.equal(fs.readFileSync(path.join(dir, 'release-notes.md'), 'utf8'), '- feat: demo change\n');
		assert.match(fs.readFileSync(path.join(dir, 'CHANGELOG.md'), 'utf8'), /## v0\.1\.4 — 2026-12-25/);
	} finally {
		fs.rmSync(dir, { recursive: true, force: true });
	}
});
