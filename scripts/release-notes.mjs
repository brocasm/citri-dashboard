import fs from 'node:fs';

const escapeRegExp = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

export function extractSection(markdown, version) {
	const heading = new RegExp(`^## ${escapeRegExp(version)}(?=\\s|$)`);
	const lines = markdown.split('\n');
	const starts = [];
	lines.forEach((line, i) => {
		if (heading.test(line)) starts.push(i);
	});
	if (starts.length === 0) return '';
	if (starts.length > 1) throw new Error(`heading "## ${version}" appears more than once`);
	const body = [];
	for (let i = starts[0] + 1; i < lines.length; i++) {
		if (/^## /.test(lines[i])) break;
		body.push(lines[i]);
	}
	return body.join('\n').trim();
}

export function promoteChangelog(markdown, { version, date }) {
	if (!/^v\d+\.\d+\.\d+$/.test(version)) throw new Error(`invalid version: ${version}`);
	if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) throw new Error(`invalid date: ${date}`);

	const heading = new RegExp(`^## ${escapeRegExp(version)}(?=\\s|$)`);
	if (markdown.split('\n').some((line) => heading.test(line))) {
		return { changelog: markdown, notes: extractSection(markdown, version), promoted: false };
	}

	const lines = markdown.split('\n');
	const unreleased = lines.map((line, i) => (/^## Unreleased\s*$/.test(line) ? i : -1)).filter((i) => i >= 0);
	if (unreleased.length === 0) throw new Error('## Unreleased heading not found');
	if (unreleased.length > 1) throw new Error('## Unreleased heading appears more than once');

	const rest = lines.slice(unreleased[0] + 1).join('\n').replace(/^\n+/, '');
	const changelog = [
		...lines.slice(0, unreleased[0] + 1),
		'',
		`## ${version} — ${date}`,
		'',
		...rest.split('\n')
	].join('\n');

	return { changelog, notes: extractSection(changelog, version), promoted: true };
}

export function entriesPresent(notes) {
	return notes.split('\n').some((line) => line.trim() !== '' && !/^#+\s*$|^#+\s/.test(line.trim()));
}

export function filterCommits(subjects) {
	return subjects
		.map((s) => s.trim())
		// ponytail: no \b after `)` — `)` and `:` are both non-word, so \b never matches there
		.filter((s) => s !== '' && !/^chore\(release\)/.test(s) && !/^ci:/.test(s) && !/^fix\(ci\):/.test(s));
}

export function fallbackNotes(subjects) {
	return filterCommits(subjects).map((s) => `- ${s}`).join('\n');
}

function parseArgs(argv) {
	const args = {};
	for (let i = 0; i < argv.length; i++) {
		if (argv[i].startsWith('--')) {
			args[argv[i].slice(2)] = argv[++i];
		}
	}
	return args;
}

export function main(argv = process.argv.slice(2)) {
	if (argv[0] !== 'promote') {
		throw new Error('usage: release-notes.mjs promote --version vX.Y.Z --date YYYY-MM-DD [--commits file] --out file [--changelog CHANGELOG.md]');
	}
	const args = parseArgs(argv.slice(1));
	const changelogPath = args.changelog ?? 'CHANGELOG.md';
	const markdown = fs.readFileSync(changelogPath, 'utf8');
	const commits = args.commits ? fs.readFileSync(args.commits, 'utf8').split('\n') : [];

	const { changelog, notes: sectionNotes, promoted } = promoteChangelog(markdown, {
		version: args.version,
		date: args.date
	});
	let notes = sectionNotes;
	if (!entriesPresent(notes)) {
		notes = fallbackNotes(filterCommits(commits));
	}
	if (notes === '') {
		console.error(
			'release-notes: no Unreleased entries and no usable commits since last tag — refusing to release'
		);
		process.exitCode = 1;
		return;
	}
	if (promoted) fs.writeFileSync(changelogPath, changelog);
	fs.writeFileSync(args.out, `${notes}\n`);
	console.error(`release-notes: ${promoted ? 'promoted' : 'resumed'} ${args.version} -> ${args.out}`);
}

if (
	import.meta.url === `file://${process.argv[1]}` ||
	process.argv[1]?.endsWith('release-notes.mjs')
) {
	try {
		main();
	} catch (err) {
		console.error(`release-notes: ${err.message}`);
		process.exit(1);
	}
}
