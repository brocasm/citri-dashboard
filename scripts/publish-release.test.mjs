import { test } from 'node:test';
import assert from 'node:assert/strict';
import { publishRelease, buildReleasePayload } from './publish-release.mjs';

const GEM = Buffer.from('fake-gem-bytes');
const SUMS = Buffer.from('abc123  citri-server.gem\n');

function fakeResponse(status, body, json = true) {
	return {
		ok: status >= 200 && status < 300,
		status,
		async json() {
			if (!json) throw new Error('no json body');
			return body;
		},
		async text() {
			return typeof body === 'string' ? body : JSON.stringify(body ?? '');
		}
	};
}

// Records every call, serves canned responses by method+URL pattern.
// fresh: tag lookup 404s, asset lists empty. republish: tag lookup 200, assets exist.
function makeFetch({ mode }) {
	const calls = [];
	const fetchImpl = async (url, init = {}) => {
		const method = (init.method ?? 'GET').toUpperCase();
		calls.push({ url: String(url), method, headers: init.headers ?? {}, body: init.body });
		const u = String(url);
		if (method === 'GET' && u.includes('/releases/tags/')) {
			return mode === 'fresh' ? fakeResponse(404, { message: 'not found' }) : fakeResponse(200, { id: 42 });
		}
		if (method === 'POST' && u.endsWith('/releases')) {
			return fakeResponse(201, { id: 42 });
		}
		if (method === 'PATCH' && /\/releases\/42$/.test(u)) {
			return fakeResponse(200, { id: 42 });
		}
		if (method === 'GET' && u.includes('/releases/42/assets')) {
			return fakeResponse(
				200,
				mode === 'fresh' ? [] : [{ id: 7, name: 'citri-server.gem' }, { id: 8, name: 'SHA256SUMS' }]
			);
		}
		if (method === 'DELETE') {
			return fakeResponse(204, '', false);
		}
		if (method === 'POST' && u.includes('/assets?')) {
			return fakeResponse(201, { id: 99 });
		}
		throw new Error(`unhandled fake-fetch call: ${method} ${u}`);
	};
	return { calls, fetchImpl };
}

const baseArgs = (fetchImpl) => ({
	tag: 'v0.1.4',
	notes: '- some notes',
	assets: [
		{ name: 'citri-server.gem', body: GEM },
		{ name: 'SHA256SUMS', body: SUMS }
	],
	gitea: { apiUrl: 'https://gitea.example/api/v1', repo: 'owner/repo', token: 'gitea-token' },
	github: {
		apiUrl: 'https://api.github.com',
		uploadsUrl: 'https://uploads.github.com',
		repo: 'brocasm/citri-server',
		token: 'gh-token'
	},
	fetchImpl,
	log: () => {}
});

test('buildReleasePayload shape', () => {
	assert.deepEqual(buildReleasePayload('v0.1.4', '- n'), {
		tag_name: 'v0.1.4',
		name: 'v0.1.4',
		body: '- n',
		draft: false,
		prerelease: false
	});
});

test('fresh publish: Gitea create + uploads, then GitHub create + uploads', async () => {
	const { calls, fetchImpl } = makeFetch({ mode: 'fresh' });
	await publishRelease(baseArgs(fetchImpl));

	const creates = calls.filter((c) => c.method === 'POST' && c.url.endsWith('/releases'));
	assert.equal(creates.length, 2);
	assert.deepEqual(JSON.parse(creates[0].body), buildReleasePayload('v0.1.4', '- some notes'));
	assert.equal(creates[0].headers.Authorization, 'token gitea-token');
	assert.equal(creates[1].headers.Authorization, 'Bearer gh-token');
	assert.equal(creates[1].headers['X-GitHub-Api-Version'], '2022-11-28');
	assert.equal(creates[1].headers['User-Agent'], 'citri-release');

	const uploads = calls.filter((c) => c.method === 'POST' && c.url.includes('/assets?'));
	assert.equal(uploads.length, 4);
	// Gitea: multipart FormData with `attachment` field, filename = asset name
	for (const up of uploads.filter((c) => c.url.includes('gitea.example'))) {
		assert.ok(up.body instanceof FormData, 'Gitea upload must be FormData');
		const file = up.body.get('attachment');
		assert.ok(file instanceof File || file?.name, 'attachment field required');
		assert.match(file.name, /^(citri-server\.gem|SHA256SUMS)$/);
	}
	// GitHub: raw bytes to uploads host, octet-stream
	const ghUploads = uploads.filter((c) => c.url.startsWith('https://uploads.github.com'));
	assert.equal(ghUploads.length, 2);
	assert.equal(ghUploads[0].headers['Content-Type'], 'application/octet-stream');
	assert.deepEqual(Buffer.from(ghUploads[0].body), GEM);
	assert.ok(ghUploads[0].url.includes('name=citri-server.gem'));
	// Gitea fully before GitHub: every Gitea call precedes every GitHub call
	const giteaIdx = calls.map((c, i) => (c.url.includes('gitea.example') ? i : -1)).filter((i) => i >= 0);
	const githubIdx = calls.map((c, i) => (c.url.includes('api.github.com') || c.url.includes('uploads.github.com') ? i : -1)).filter((i) => i >= 0);
	assert.ok(giteaIdx.length > 0 && githubIdx.length > 0);
	assert.ok(Math.max(...giteaIdx) < Math.min(...githubIdx));
});

test('re-publish: existing release PATCHed, existing assets DELETE then re-uploaded, no create', async () => {
	const { calls, fetchImpl } = makeFetch({ mode: 'republish' });
	await publishRelease(baseArgs(fetchImpl));

	assert.equal(calls.filter((c) => c.method === 'POST' && c.url.endsWith('/releases')).length, 0);
	const patches = calls.filter((c) => c.method === 'PATCH');
	assert.equal(patches.length, 2);
	assert.deepEqual(JSON.parse(patches[0].body), { name: 'v0.1.4', body: '- some notes' });

	const deletes = calls.filter((c) => c.method === 'DELETE');
	assert.equal(deletes.length, 4);
	assert.ok(deletes.some((c) => c.url.includes('gitea.example') && c.url.endsWith('/assets/7')));
	assert.ok(deletes.some((c) => c.url.includes('api.github.com') && c.url.endsWith('/releases/assets/7')));
	assert.equal(calls.filter((c) => c.method === 'POST' && c.url.includes('/assets?')).length, 4);
});

test('error propagation: 500 rejects with status and body excerpt', async () => {
	const fetchImpl = async () => fakeResponse(500, 'boom happened');
	await assert.rejects(() => publishRelease(baseArgs(fetchImpl)), /500.*boom happened/);
});
