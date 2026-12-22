<script>
  import {
    EM_DASH, PLACEHOLDER_ROW_MESSAGES, filterRequests, fmtInt,
    mapRequestRow, searchRequests
  } from '#lib/derive.js';

  let { snapshot = null, status = 'connecting' } = $props();

  let finish = $state('all');
  let search = $state('');

  const requests = $derived(snapshot ? snapshot.requests : []);
  const kept = $derived(snapshot ? snapshot.requests_kept : null);
  const countLabel = $derived(
    snapshot === null ? EM_DASH :
    kept !== null && kept !== undefined && requests.length < kept
      ? `latest ${requests.length} of ${fmtInt(kept)} kept`
      : `showing ${requests.length} of requests_kept ${kept === null || kept === undefined ? EM_DASH : fmtInt(kept)}`
  );
  const rows = $derived(
    searchRequests(filterRequests(requests.map(mapRequestRow), finish), search)
  );
  const filtered = $derived(finish !== 'all' || search.trim() !== '');
  const emptyMessage = $derived(
    status === 'connecting' && snapshot === null ? PLACEHOLDER_ROW_MESSAGES.connecting :
    filtered ? PLACEHOLDER_ROW_MESSAGES.filteredEmpty :
    PLACEHOLDER_ROW_MESSAGES.noRows
  );
</script>

<section class="card" aria-label="Recent requests">
  <h2>Recent requests <span class="log-counts num">{countLabel}</span></h2>
  <div class="controls">
    <label>Finish
      <select bind:value={finish} aria-label="Filter by finish reason">
        <option value="all">All</option>
        <option value="stop">stop</option>
        <option value="error">error</option>
        <option value="disconnect">disconnect</option>
        <option value="rejected">rejected</option>
      </select>
    </label>
    <label>Search id
      <input bind:value={search} type="search" placeholder="id…" aria-label="Search by request id">
    </label>
  </div>
  <div class="table-wrap">
    <table hidden={rows.length === 0}>
      <caption class="sr-only">Recent completion requests, newest first</caption>
      <thead><tr>
        <th scope="col">id</th><th scope="col">time</th><th scope="col">finish</th>
        <th scope="col" class="right">prompt</th><th scope="col" class="right">cached</th>
        <th scope="col" class="right">output</th><th scope="col" class="right">prefill tok/s</th>
        <th scope="col" class="right">decode tok/s</th><th scope="col" class="right">wall s</th>
        <th scope="col">error class</th>
      </tr></thead>
      <tbody>
        {#each rows as r (r.idFull)}
          <tr class={r.errorClass !== EM_DASH ? 'row-error' : ''}>
            <td><code title={r.idFull}>{r.idShort}</code></td>
            <td class="num">{r.time}</td>
            <td><span class={`badge ${r.finishVariant}`}>{r.finish}</span></td>
            <td class="right">{r.prompt}</td>
            <td class="right">{r.cached}</td>
            <td class="right">{r.output}</td>
            <td class="right fg-info">{r.prefillTokS}</td>
            <td class="right fg-success">{r.decodeTokS}</td>
            <td class="right">{r.wall}</td>
            <td>
              {#if r.errorClass}
                <span class="err-class">{r.errorClass}</span>
                <span class="sr-only">{r.errorText}</span>
              {:else}
                {EM_DASH}
              {/if}
            </td>
          </tr>
        {/each}
      </tbody>
    </table>
    {#if rows.length === 0}
      <p class="empty">{emptyMessage}</p>
    {/if}
  </div>
</section>
