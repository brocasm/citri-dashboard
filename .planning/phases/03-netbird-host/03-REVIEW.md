# 03-REVIEW — correctness + ponytail review, commit b5784c3

Scope: `git show b5784c3` — `allowed_host: nil` keyword in
`lib/citri/dashboard/middleware.rb`, README, `examples/config.ru`, 5 new tests.

## Verification (run, not guessed)

```
docker run --rm -v "$PWD":/repo -w /repo ruby:3.3 sh -c \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
→ 60 runs, 827 assertions, 0 failures, 0 errors, 0 skips
```

Claim GREEN reproduced exactly (60/827). Extra adversarial probes (throwaway,
not committed): octal forms `100.144.33.005`/`0177.0.0.1` → rejected;
mapped-IPv6 `::ffff:fd00::1` → `IPAddr::InvalidAddressError`; malformed
brackets `[fd00::1`, `fd00::1]:8787` → 400; suffix `100.144.33.185.evil.example`
→ 400. All behave as the commit message claims.

## Correctness

- **Default unchanged** — `allowed_host: nil` leaves `@allowed_hosts` unset;
  `local_authority?` (`middleware.rb:218-229`) short-circuits `return false if
  @allowed_hosts.nil?` (`:224`) before any allow-list logic. Pre-existing loopback
  tests plus `test_default_middleware_still_rejects_non_loopback_host`
  (test/middleware_test.rb:326-330) cover it. The refactor of the old
  `local_authority?` into the new one preserves the loopback branch exactly
  (same regex, same `valid_port?` semantics).
- **Early validation** (`middleware.rb:31-41`): IP-only, no port/CIDR/wildcard,
  unspecified (`0.0.0.0`, `::`) rejected, `ArgumentError` at construction. Sound.
- **400 message** names the configured host (`:53-59`) — matches commit message.
- **Docs match code**: README.md:54-60 and examples/config.ru:22-24 describe
  exactly the implemented behavior (exact IP + optional port + loopback;
  anything else 400). Verified against the code above.
- Tests cover accept/reject/default/IPv6/invalid-construction across all three
  route families (middleware_test.rb:307-345). Good coverage for the diff size.

## Ponytail

Lean already. Ship. One keyword param, no new abstraction, no new dependency
(stdlib `ipaddr`), 40-line test addition. Nothing to cut.

Nits (non-blocking, no action required):

- `middleware.rb:37`: `ip.to_s == '0.0.0.0' || ip.to_s == '::'` — fine as-is;
  `IPAddr#to_s` normalizes, so this is exact. No change needed.
- README.md:59: minor prose wrap ("anything else still gets 400. Requests to
  other paths pass through") — cosmetic only.

## Blockers

None.

**Verdict: APPROVE.** Tests reproduce GREEN (60 runs / 827 assertions);
default behavior byte-for-byte unchanged; docs consistent with code.
Security caveats are deployment-level and tracked in `03-SECURITY.md` (F1:
`/v1` unauthenticated when `Server.app` is booted with a non-loopback `host:`).
