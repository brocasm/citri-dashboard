<script>
  // HF13: login page at the design-system standard. Dark is the default
  // (app.html pre-paint; data-theme="dark" kept for SSR/no-JS). POST stays on
  // the backend (cookie + 302 /monitor unchanged); the feedback region is for
  // assistive tech — the wrong-token POST navigates to the pinned 401 JSON.
  let submitting = $state(false);
</script>

<svelte:head><title>citri login</title></svelte:head>

<main data-theme="dark">
  <!-- Hard-coded action "/dashboard/login": SvelteKit leaves literal form
       actions verbatim (paths.base does not rewrite them), so the POST lands
       on the backend Session route outside /monitor. -->
  <form class="card login-card" method="post" action="/dashboard/login"
        onsubmit={() => { submitting = true }}>
    <h2>citri login</h2>
    <label for="token">Access token</label>
    <input id="token" name="token" type="password" required
           autocomplete="current-password" autofocus />
    <button type="submit" class="ui-btn login-submit" aria-disabled={submitting}
            disabled={submitting}>{submitting ? 'Signing in…' : 'Sign in'}</button>
    <p class="login-note">Wrong token: the server answers 401 — go back and retry.</p>
    <p role="status" aria-live="assertive">{submitting ? 'Signing in…' : ''}</p>
  </form>
</main>

<style>
  /* Minimal layout: one centered card, no sidebar/tabs. Design-system tokens
     only (Tailwind native, no DaisyUI — HF13 arbitrage, commit message). */
  .login-card {
    max-width: 360px; margin: 18vh auto 0; display: flex;
    flex-direction: column; gap: 10px;
  }
  .login-card label {
    color: var(--muted); font-size: 10px; text-transform: uppercase;
    letter-spacing: 0.12em;
  }
  .login-card input {
    background: var(--bg); color: var(--fg); border: 1px solid var(--border);
    border-radius: 2px; font: inherit; padding: 8px 10px;
  }
  .login-card input:focus-visible { outline: 2px solid var(--info); outline-offset: 1px; }
  .login-submit { align-self: flex-start; padding: 6px 16px; }
  .login-submit:focus-visible { outline: 2px solid var(--info); outline-offset: 1px; }
  .login-note { margin: 0; color: var(--muted); font-size: 11px; }
</style>