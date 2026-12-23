<script>
  import { EM_DASH, infoValue, updateBadge } from '#lib/derive.js';

  let { info = null, engine = null } = $props();

  const updates = $derived(info ? info.updates : null);
  const citriUpdate = $derived(updateBadge(updates ? updates.citri : null));
  const dashboardUpdate = $derived(updateBadge(updates ? updates.dashboard : null));
  const backend = $derived(infoValue(engine ? engine.model : null));
</script>

<section class="grid cards" aria-label="Info">
  <div class="card">
    <div class="label">citri-core version</div>
    <div class="value wrap num">{infoValue(info ? info.citri_version : null)}</div>
  </div>
  <div class="card">
    <div class="label">Backend</div>
    <div class="value wrap" title={backend}>{backend}</div>
  </div>
  <div class="card">
    <div class="label">Dashboard version</div>
    <div class="value wrap num">{infoValue(info ? info.dashboard_version : null)}</div>
  </div>
  <div class="card">
    <div class="label">Mode</div>
    <div class="value wrap">{infoValue(info ? info.mode : null)}</div>
  </div>
  <div class="card">
    <div class="label">citri-core updates</div>
    <div class="value wrap"><span class={`badge ${citriUpdate.variant}`}>{citriUpdate.label}</span></div>
  </div>
  <div class="card">
    <div class="label">Dashboard updates</div>
    <div class="value wrap"><span class={`badge ${dashboardUpdate.variant}`}>{dashboardUpdate.label}</span></div>
  </div>
</section>
<p class="side-line">Update status is checked on the server (5-minute cache) against the GitHub default branch; unknown when it cannot be verified.</p>