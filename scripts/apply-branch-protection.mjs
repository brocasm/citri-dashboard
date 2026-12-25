/**
 * Idempotent branch protection applier via the Gitea REST API.
 *
 * Mirrors the IntranetFullstack pattern: on every push to main and on
 * workflow_dispatch, re-apply the expected rules against the live repository
 * through the Gitea API.
 *
 * Environment variables:
 *   GITEA_TOKEN       — repo-scoped access token with repository write + admin scope
 *   GITHUB_REPOSITORY — owner/repo string (e.g. "Grevire/citri-server")
 *   GITEA_API_URL     — base URL of the Gitea API (default: ${GITHUB_SERVER_URL}/api/v1)
 *   GITHUB_SERVER_URL — base URL of the Gitea server (used to derive default API URL)
 *
 * Rule for `main`: enable_push stays true because release.yml pushes the
 * version-bump commit and tag directly to main (direct push). The status
 * check therefore gates PR merges only, not direct pushes.
 *
 * The status context must match the `<Workflow name> / <Job name> (<event>)`
 * format Gitea reports for ci.yml. Verified on commit 92f05fe via:
 *   GET /repos/Grevire/citri-server/commits/<sha>/status
 */

export function buildBranchProtectionBodies() {
	return [
		{
			branch_name: 'main',
			enable_push: true,
			enable_status_check: true,
			status_check_contexts: ['ci / gate (pull_request)']
		}
	];
}

async function applyRule(rule, { API_BASE, TOKEN, owner, repo }) {
	const protections = await fetch(
		`${API_BASE}/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/branch_protections`,
		{ headers: { Authorization: `token ${TOKEN}`, Accept: 'application/json' } }
	).then((r) => {
		if (!r.ok) throw new Error(`GET branch_protections failed: ${r.status}`);
		return r.json();
	});

	const existing = protections.find((p) => p.branch_name === rule.branch_name);

	const url = existing
		? `${API_BASE}/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/branch_protections/${encodeURIComponent(rule.branch_name)}`
		: `${API_BASE}/repos/${encodeURIComponent(owner)}/${encodeURIComponent(repo)}/branch_protections`;

	const method = existing ? 'PATCH' : 'POST';
	const res = await fetch(url, {
		method,
		headers: {
			Authorization: `token ${TOKEN}`,
			Accept: 'application/json',
			'Content-Type': 'application/json'
		},
		body: JSON.stringify(rule)
	});

	const body = await res.text();
	if (!res.ok)
		throw new Error(`${method} ${rule.branch_name} failed: ${res.status} - ${body.slice(0, 500)}`);
	console.log(`${method} ${rule.branch_name}: OK`);
}

export async function main() {
	const REPOSITORY = process.env.GITHUB_REPOSITORY;
	const TOKEN = process.env.GITEA_TOKEN;
	const API_BASE = process.env.GITEA_API_URL ?? `${process.env.GITHUB_SERVER_URL}/api/v1`;

	if (!REPOSITORY) throw new Error('GITHUB_REPOSITORY is required');
	if (!TOKEN) throw new Error('GITEA_TOKEN is required');
	if (!API_BASE) throw new Error('GITEA_API_URL or GITHUB_SERVER_URL is required');

	const [owner, repo] = REPOSITORY.split('/');
	if (!owner || !repo) throw new Error('GITHUB_REPOSITORY must be in "owner/repo" format');

	const rules = buildBranchProtectionBodies();
	for (const rule of rules) {
		await applyRule(rule, { API_BASE, TOKEN, owner, repo });
	}
	console.log('Branch protection applied successfully.');
}

if (
	import.meta.url === `file://${process.argv[1]}` ||
	process.argv[1]?.endsWith('apply-branch-protection.mjs')
) {
	main().catch((err) => {
		console.error(err.message);
		process.exit(1);
	});
}
