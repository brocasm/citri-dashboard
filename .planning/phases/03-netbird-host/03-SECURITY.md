# 03-SECURITY — Host-validation relaxation (`allowed_host`), commit b5784c3

Audited: `lib/citri/dashboard/middleware.rb` @ b5784c3 (236 lines). Interacting
component: `Citri::Server.app(engine, host: nil)` in citri-core
(`lib/citri/server.rb:42-58`). Review-only; no code modified.

## Threat model and verdicts

| Vector | Verdict | Evidence |
|--------|---------|----------|
| DNS rebinding | **PASS** | Only an exact IP literal is accepted. `evil.example`, `100.144.33.185.evil.example` → 400 (test/middleware_test.rb:316-324; re-probed live: 400). No name is ever resolved (`middleware.rb:218-229` matches literals only). |
| Suffix bypass | **PASS** | Anchored `\A...\z` regex (`middleware.rb:222`) plus exact membership check against `@allowed_hosts` (`:225`). Probed: `100.144.33.185.evil.example` → 400. |
| Port tricks | **PASS** | Loopback path: port must be `nil` or 1..65535 (`valid_port?`, `:223,231-233`). Allowed-host path: bracketed form uses the same regex; unbracketed split requires port 1..65535 (`:227-228`). Probed: `:0`, `:99999`, `:8787`, `[fd00::1]:8787` all behave correctly (tests at middleware_test.rb:320, 335). Malformed brackets `[fd00::1`, `fd00::1]:8787` → 400 (probed). |
| IPv6 canonicalization | **PASS** | IPv6 Host is only accepted bracketed, and `IPAddr.new(allowed_host)` normalizes before matching (`:40` stores `ip.to_s` / `[ip.to_s]`). `::ffff:`-mapped IPv6 is rejected as an invalid address by IPAddr (probed), so no mapped-vs-native alias. |
| Wildcard / unspecified IP | **PASS** | `*`, CIDR, hostnames, ports and empty strings raise `ArgumentError` at construction (`:31-36`); `0.0.0.0` / `::` raise explicitly (`:37`). Octal/leading-zero octet forms (`100.144.33.005`, `0177.0.0.1`) are rejected by `IPAddr.new` (probed) — no octal-notation bypass. |
| Default behavior unchanged | **PASS** | `allowed_host: nil` → `@allowed_hosts` never set; `local_authority?` returns false before any allow-list check (`:224`), identical to the pre-change loopback-only rule. Test `test_default_middleware_still_rejects_non_loopback_host` (middleware_test.rb:326-330) plus the untouched pre-existing suite confirm it. |

## Findings

### F1 (Medium, operational — not a code defect): `/v1` exposure depends on `host:` at `Citri::Server.app`

`Citri::Server.app(engine, host: nil)` skips the core loopback gate entirely
(`citri-core/lib/citri/server.rb:44-46`: `local = host && loopback?(host)` is
falsy, so the `local_authority?` refusal never runs). If the stack is booted
with `host: nil` to listen on the Netbird interface, **`/v1` (OpenAI routes)
and the chat UI are served with no Host validation and no authentication** to
every peer that can reach `100.144.33.185`. The dashboard middleware only
guards `/metrics`, `/metrics/stream`, `/monitor*`; other paths pass through
(`middleware.rb:50`). This is a citri-core property, unchanged by b5784c3, but
the wave's purpose is exactly this deployment, so it must be called out.

**Consequence (ops, no code fix possible in this diff):** the core gate only
activates for a *loopback* `host:` (`server.rb:44`: `local = host &&
loopback?(host)`). Any non-loopback binding — `host: nil` or
`host: '100.144.33.185'` — leaves `/v1` and the chat UI open to every Netbird
peer that can route to the address, with no Host check and **no built-in
auth**. The only controls are Netbird peer ACLs (restrict who may reach
`100.144.33.185`) or running `/v1` in a separate loopback-only process.
`allowed_host` does not change this: it guards only the three dashboard
routes.

### F2 (Low, informational): Netbird binding scope

Binding/pinning `100.144.33.185` excludes LAN/WAN interfaces at the socket
level (listener bound to that address only) and at the Host-authority level
(other hosts get 400). Residual exposure is exactly the set of Netbird peers
allowed to route to that IP — a network-policy boundary, not an app one. No
code change; note it in the runbook.

### F3 (Low, informational): no rate limiting on the allow-listed routes

`/metrics/stream` caps subscribers (503 beyond cap) but an unauthenticated
peer on the Netbird can poll `/metrics?all_requests=true` freely. Acceptable
for a VPN-only interface; revisit only if the VPN membership grows.

## Operational note (required)

`allowed_host` pins one exact address beside loopback. Netbird IP binding
excludes LAN/WAN exposure, but `/v1` under `Citri::Server.app(engine, host:
nil)` has **no built-in auth** and no Host check in that mode — see F1. Keep
`/v1` loopback-bound or behind Netbird ACLs.

**Overall: PASS** — no blocking security finding in the diff itself; F1 is a
deployment requirement already satisfiable with existing knobs.
