<script>
  import { EM_DASH, backendsView, infoValue, updateBadge } from '#lib/derive.js';

  let { info = null, engine = null } = $props();

  const updates = $derived(info ? info.updates : null);
  const citriUpdate = $derived(updateBadge(updates ? updates.citri : null));
  const dashboardUpdate = $derived(updateBadge(updates ? updates.dashboard : null));
  const backend = $derived(infoValue(engine ? engine.model : null));

  const backends = $derived(backendsView(info));
  const rows = $derived(backends.rows);
  let picked = $state(null);
  const selectedName = $derived(
    picked && rows.some((r) => r.name === picked)
      ? picked
      : (backends.activeIndex >= 0 ? rows[backends.activeIndex].name : (rows[0]?.name ?? null))
  );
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
  <div class="card backends-card">
    <div class="label">Backends</div>
    {#if rows.length === 0}
      <p class="empty">No backends reported.</p>
    {:else}
      <div class="tabs" role="tablist" aria-label="Backends">
        {#each rows as row (row.name)}
          <button type="button" role="tab" aria-selected={row.name === selectedName ? 'true' : 'false'}
                  onclick={() => { picked = row.name; }}>{row.name}</button>
        {/each}
      </div>
      <div class="table-wrap">
        <table>
          <thead>
            <tr><th scope="col">Backend</th><th scope="col">Gem</th><th scope="col">Installed</th>
                <th scope="col">Latest</th><th scope="col">Update</th></tr>
          </thead>
          <tbody>
            {#each rows as row (row.name)}
              <tr class:selected={row.name === selectedName}>
                <th scope="row">{row.name}
                  {#if row.active}<span class="badge info">active</span>{/if}
                </th>
                <td title={row.gem}>{row.gem}</td>
                <td class="num">{row.installed}</td>
                <td class="num">{row.latest}</td>
                <td><span class={`badge ${row.variant}`}>{row.updateLabel}</span></td>
              </tr>
            {/each}
          </tbody>
        </table>
      </div>
    {/if}
  </div>
</section>
<p class="side-line">Update status is checked on the server (5-minute cache): gems against RubyGems, the dashboard against GitHub releases; unknown when it cannot be verified.</p>
