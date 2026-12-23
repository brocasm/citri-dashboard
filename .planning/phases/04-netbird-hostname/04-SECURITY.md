# 04-SECURITY — threat model: `allowed_host` accepts exact FQDN (commit 8fd6c38)

Auditor: security review agent. Scope: `git show 8fd6c38` on branch `netbird-hostname`.
Code under review: `lib/citri/dashboard/middleware.rb` (init parse L33–55, guard L233–245).

## Verdict: PASS

No blocking security findings. Three informational notes below; none require code change in this wave.

## Threat-by-threat analysis (exact line refs in middleware.rb)

1. **DNS rebinding** — NOT a regression. A rebinding attacker controls only their own
   domain; the browser then sends `Host: attacker.example`, which fails exact-match
   (L241/L244) → 400. The check passes only when the Host equals a configured
   authority, so rebinding succeeds only if the attacker controls DNS for the exact
   allow-listed name. Trust boundary: `cachyos-ia.netbird.grevire` lives in the
   Netbird-managed internal zone; an attacker able to spoof it already controls the
   mesh management plane. Off-mesh attackers cannot resolve the name at all.
   Informational: pinning an FQDN shifts trust from IP-pinning to Netbird-DNS trust.
   Mitigation already implicit: only allow-list Netbird-managed names (`.grevire`
   internal zone), never public zones.

2. **Suffix/prefix bypass** — blocked. Matching is exact `include?` on the full
   downcased host (L241) or on the port-stripped host (L243–244, non-greedy prefix,
   anchored `\z`). `100.144.33.185.evil.example`, `cachyos-ia.netbird.grevire.evil.example`
   tested → 400 (test L375). `a:b:8787` splits at the LAST valid colon boundary only
   into `a:b`, never into a list member. No prefix/suffix path exists.

3. **Case folding** — safe. Config entries downcased at parse (L50); request host
   downcased at match (L240); `FQDN_RE` is `/i` (L23). IPv4 is numeric; non-ASCII
   host bytes are untouched by `downcase` on the binary string (L234/240) and can
   never equal an ASCII config entry. `CACHYOS-IA.NETBIRD.GREVIRE:8787` tested → 200.

4. **Trailing dot** — consistent rejection, no asymmetry. `cachyos-ia.netbird.grevire.`
   fails `FQDN_RE` (`[a-z]{2,63}\z`, L23) at config time (tested L387) and fails both
   match paths at request time (no port tail, no exact match) → 400. (Loopback
   `localhost.` remains accepted at L221 — pre-existing, unchanged by this diff.)

5. **Wildcard / CIDR / port / userinfo / scheme rejection at config** — all rejected
   with `ArgumentError` at startup, all tested (test L383–393): `*`, `*.netbird.grevire`
   (fail `FQDN_RE` label charset, L23); `100.144.33.185/24` (explicit `/` guard, L41);
   `cachyos-ia.netbird.grevire:8787`, `http://…` (`:`/`/` impossible in `FQDN_RE`, and
   `IPAddr.new` fails first); `cache_host.netbird.grevire` (underscore rejected by
   label charset); `0.0.0.0`, `::` (unspecified-address guard, L47); stray commas
   (`split(',', -1)` + empty-entry guard, L36–37).

6. **Comma parsing** — sound. `split(',', -1)` keeps trailing empties so `100.144.33.185,`
   and `,name` and `a,,b` all raise (L36–37); entries stripped (L39), so `'ip, name'`
   with spaces parses; a comma can never appear inside a valid IP or FQDN entry.

7. **IPv6 canonicalization** — sound. `IPAddr.new` normalizes; both `ip.to_s` and
   `[ip]` forms are stored (L48). Request `[fd00::1]` matches directly (L241);
   `[fd00::1]:8787` matches via the port-split regex (L243–244, prefix `[fd00::1]`).
   Zone IDs (`%eth0`) are rejected by `IPAddr` and by `FQDN_RE`. Tested (test L332–337).

8. **Default `nil` unchanged** — confirmed. `@allowed_hosts` stays `nil` when the option
   is absent; `local_authority?` returns `false` for any non-loopback host at L239
   before any allow-list logic runs. Loopback branch (L237–238) is byte-identical to
   pre-diff code. Test `test_default_middleware_still_rejects_non_loopback_host` (L326)
   pins this.

## Informational notes (no code change required this wave)

- **I1 (residual):** If the FQDN is ever re-assigned to a different mesh peer while
  this allow-list persists, that peer's server would accept requests carrying the old
  name as Host. Operational hygiene: rotate `allowed_host` when Netbird hostnames move.
- **I2 (nit, validation laxness):** `delete_prefix('[')` / `delete_suffix(']')` are
  independent (L42), so a config value like `'[fd00::1'` (unclosed bracket) is accepted
  and canonicalized to `fd00::1`. No security impact — the stored entry is still a
  specific address — cosmetic only.
- **I3 (standing operational F1, carried from phase 03):** `/v1` behind
  `Citri::Server.app(engine, host: nil)` has **no built-in auth** on the Netbird
  interface. The middleware Host guard covers only `/metrics`, `/metrics/stream`,
  `/monitor*`; everything else passes through unguarded (L64). Binding `host: nil`
  exposes the whole inner app to every mesh member. Keep `host:` bound to the intended
  interface and treat Netbird membership as the access boundary for `/v1`.

Verification: full suite GREEN in `ruby:3.3` — `64 runs, 903 assertions, 0 failures, 0 errors, 0 skips`.
