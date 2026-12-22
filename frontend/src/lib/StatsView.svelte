<script>
  import {
    EM_DASH, draftsView, finishCounts, fmtInt, statsRow, totalsView
  } from '#lib/derive.js';

  let { snapshot = null } = $props();

  const totals = $derived(snapshot ? snapshot.totals : null);
  const tv = $derived(totalsView(totals));
  const fc = $derived(finishCounts(snapshot ? snapshot.finish_counts : null));
  const stats = $derived(snapshot ? snapshot.stats : null);
  const dec = $derived(statsRow(stats?.decode_tok_s, 1));
  const prompt = $derived(statsRow(stats?.prompt_tok_s, 1));
  const wall = $derived(statsRow(stats?.wall_s, 2));
  const rows = $derived([
    ['mean', dec.cells[0], prompt.cells[0], wall.cells[0]],
    ['median', dec.cells[1], prompt.cells[1], wall.cells[1]],
    ['p95', dec.cells[2], prompt.cells[2], wall.cells[2]],
    ['min', dec.cells[3], prompt.cells[3], wall.cells[3]],
    ['max', dec.cells[4], prompt.cells[4], wall.cells[4]],
    ['n', dec.cells[5], prompt.cells[5], wall.cells[5]]
  ]);
  const acceptance = $derived(
    totals && typeof totals.drafts_offered === 'number' && totals.drafts_offered > 0 &&
    typeof totals.drafts_accepted === 'number'
      ? `${Math.round((100 * totals.drafts_accepted) / totals.drafts_offered)}%`
      : EM_DASH
  );
</script>

<section class="card" aria-label="Cumulative statistics">
  <h2>Cumulative totals</h2>
  <div class="cum-total num">{tv.total} <small>tokens total</small></div>
  <div class="cum-grid">
    <div><span class="label">Prefilled</span><span class="value num">{tv.prefilled}</span></div>
    <div><span class="label">Cached</span><span class="value num">{tv.cached}</span></div>
    <div><span class="label">Decoded</span><span class="value num">{tv.decoded}</span></div>
    <div><span class="label">Cache usage</span><span class="value num">{tv.cacheUsage}</span></div>
    <div><span class="label">Requests</span><span class="value num">{totals ? fmtInt(totals.requests) : EM_DASH}</span></div>
    <div><span class="label">Draft acceptance</span><span class="value num">{acceptance}</span></div>
  </div>
  <p class="side-line num">Drafts: {draftsView(totals)}</p>
  <div class="finish-line">
    <span class="label">Finish counts</span>
    <div class="log-counts num">
      stop <span class="badge success">{fc.stop}</span>
      error <span class="badge danger">{fc.error}</span>
      disconnect <span class="badge warning">{fc.disconnect}</span>
      rejected <span class="badge secondary">{fc.rejected}</span>
    </div>
  </div>
</section>

<section class="card" aria-label="Distribution statistics">
  <h2>Distributions <span class="log-counts">bounded history, positive samples</span></h2>
  <div class="table-wrap">
    <table>
      <caption class="sr-only">Distribution statistics for decode tokens per second, prompt tokens per second, and wall time in seconds</caption>
      <thead><tr>
        <th scope="col">statistic</th>
        <th scope="col" class="right">decode tok/s</th>
        <th scope="col" class="right">prompt tok/s</th>
        <th scope="col" class="right">wall s</th>
      </tr></thead>
      <tbody>
        {#each rows as [name, a, b, c] (name)}
          <tr>
            <th scope="row">{name}</th>
            <td class="right num">{a}</td>
            <td class="right num">{b}</td>
            <td class="right num">{c}</td>
          </tr>
        {/each}
      </tbody>
    </table>
  </div>
</section>
