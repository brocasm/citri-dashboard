import fs from 'node:fs';

export function buildReleasePayload(tag, notes) {
	return { tag_name: tag, name: tag, body: notes, draft: false, prerelease: false };
}

async function readError(res) {
	try {
		return (await res.text()).slice(0, 500);
	} catch {
		return '';
	}
}

async function checkedJson(fetchImpl, url, init) {
	const res = await fetchImpl(url, init);
	if (!res.ok) {
		throw new Error(`${init.method ?? 'GET'} ${url} failed: ${res.status} - ${await readError(res)}`);
	}
	return res.json();
}

async function checked(fetchImpl, url, init) {
	const res = await fetchImpl(url, init);
	if (!res.ok) {
		throw new Error(`${init.method ?? 'GET'} ${url} failed: ${res.status} - ${await readError(res)}`);
	}
	return res;
}

async function upsertRelease(fetchImpl, { apiUrl, repo, tag, notes, headers, log }) {
	const tagUrl = `${apiUrl}/repos/${repo}/releases/tags/${encodeURIComponent(tag)}`;
	const res = await fetchImpl(tagUrl, { headers });
	if (res.status === 404) {
		log(`creating release ${tag}`);
		const created = await checkedJson(fetchImpl, `${apiUrl}/repos/${repo}/releases`, {
			method: 'POST',
			headers: { ...headers, 'Content-Type': 'application/json' },
			body: JSON.stringify(buildReleasePayload(tag, notes))
		});
		return created.id;
	}
	if (!res.ok) {
		throw new Error(`GET ${tagUrl} failed: ${res.status} - ${await readError(res)}`);
	}
	const existing = await res.json();
	log(`syncing release ${tag} (id ${existing.id})`);
	await checked(fetchImpl, `${apiUrl}/repos/${repo}/releases/${existing.id}`, {
		method: 'PATCH',
		headers: { ...headers, 'Content-Type': 'application/json' },
		body: JSON.stringify({ name: tag, body: notes })
	});
	return existing.id;
}

async function publishToGitea({ tag, notes, assets, gitea, fetchImpl, log }) {
	const headers = { Authorization: `token ${gitea.token}`, Accept: 'application/json' };
	const id = await upsertRelease(fetchImpl, {
		apiUrl: gitea.apiUrl,
		repo: gitea.repo,
		tag,
		notes,
		headers,
		log
	});
	const existing = await checkedJson(fetchImpl, `${gitea.apiUrl}/repos/${gitea.repo}/releases/${id}/assets`, {
		headers
	});
	for (const asset of assets) {
		const dup = existing.find((a) => a.name === asset.name);
		if (dup) {
			log(`replacing Gitea asset ${asset.name}`);
			await checked(fetchImpl, `${gitea.apiUrl}/repos/${gitea.repo}/releases/${id}/assets/${dup.id}`, {
				method: 'DELETE',
				headers
			});
		}
		const form = new FormData();
		form.append('attachment', new Blob([asset.body]), asset.name);
		await checked(
			fetchImpl,
			`${gitea.apiUrl}/repos/${gitea.repo}/releases/${id}/assets?name=${encodeURIComponent(asset.name)}`,
			{ method: 'POST', headers, body: form }
		);
	}
}

async function publishToGithub({ tag, notes, assets, github, fetchImpl, log }) {
	const headers = {
		Authorization: `Bearer ${github.token}`,
		Accept: 'application/vnd.github+json',
		'X-GitHub-Api-Version': '2022-11-28',
		'User-Agent': 'citri-release'
	};
	const id = await upsertRelease(fetchImpl, {
		apiUrl: github.apiUrl,
		repo: github.repo,
		tag,
		notes,
		headers,
		log
	});
	const existing = await checkedJson(fetchImpl, `${github.apiUrl}/repos/${github.repo}/releases/${id}/assets?per_page=100`, {
		headers
	});
	for (const asset of assets) {
		const dup = existing.find((a) => a.name === asset.name);
		if (dup) {
			log(`replacing GitHub asset ${asset.name}`);
			await checked(fetchImpl, `${github.apiUrl}/repos/${github.repo}/releases/assets/${dup.id}`, {
				method: 'DELETE',
				headers
			});
		}
		await checked(
			fetchImpl,
			`${github.uploadsUrl}/repos/${github.repo}/releases/${id}/assets?name=${encodeURIComponent(asset.name)}`,
			{ method: 'POST', headers: { ...headers, 'Content-Type': 'application/octet-stream' }, body: asset.body }
		);
	}
}

export async function publishRelease({
	tag,
	notes,
	assets,
	gitea,
	github,
	fetchImpl = fetch,
	log = console.error
}) {
	if (!/^v\d+\.\d+\.\d+$/.test(tag)) throw new Error(`invalid tag: ${tag}`);
	await publishToGitea({ tag, notes, assets, gitea, fetchImpl, log });
	await publishToGithub({ tag, notes, assets, github, fetchImpl, log });
}

export async function main(env = process.env) {
	const required = ['TAG', 'GITEA_TOKEN', 'GITEA_API_URL', 'GITEA_REPO', 'GITHUB_TOKEN', 'GITHUB_REPO'];
	for (const key of required) {
		if (!env[key]) throw new Error(`missing required env: ${key}`);
	}
	const notes = fs.readFileSync('release-notes.md', 'utf8').trim();
	if (!notes) throw new Error('release-notes.md is empty');
	const assets = ['citri-server.gem', 'SHA256SUMS'].map((name) => {
		const body = fs.readFileSync(`release-assets/${name}`);
		if (body.length === 0) throw new Error(`release-assets/${name} is empty`);
		return { name, body };
	});
	await publishRelease({
		tag: env.TAG,
		notes,
		assets,
		gitea: { apiUrl: env.GITEA_API_URL, repo: env.GITEA_REPO, token: env.GITEA_TOKEN },
		github: {
			apiUrl: env.GITHUB_API_URL ?? 'https://api.github.com',
			uploadsUrl: env.GITHUB_UPLOADS_URL ?? 'https://uploads.github.com',
			repo: env.GITHUB_REPO,
			token: env.GITHUB_TOKEN
		}
	});
}

if (
	import.meta.url === `file://${process.argv[1]}` ||
	process.argv[1]?.endsWith('publish-release.mjs')
) {
	main().catch((err) => {
		console.error(err.message);
		process.exit(1);
	});
}
