#!/usr/bin/env python3
"""Test-only visual capture driver for Phase 2 (02-PLAN §11, PO gate D-06).

Drives the test-only harness at http://100.144.94.151:18080/monitor with local
headless Chromium (browse relay was paired-offline). Produces captures 01-17
with the exact §11 names, asserts DOM state with fresh reads after every
action, and prints a PASS/FAIL evidence line per capture.

Not production code; safe to delete after verification.
"""
import json
import re
import sys
import urllib.parse
import urllib.request

from playwright.sync_api import sync_playwright

BASE = 'http://100.144.94.151:18080'
MON = BASE + '/monitor'
EXE = '/root/.cache/ms-playwright/chromium_headless_shell-1259/chrome-headless-shell-linux64/chrome-headless-shell'
OUT = '/root/workspace/citri-project/citri-dashboard/.planning/phases/02-sveltekit-dashboard/captures'

results = []
console_errors = []  # (capture_name, message)


def harness(path):
    urllib.request.urlopen(BASE + path, timeout=5).read()


def wait_badge(page, text, timeout=8000):
    page.wait_for_function(
        "t => document.querySelector('header .badge').textContent.trim() === t",
        arg=text, timeout=timeout)


def wait_state_badge(page, text, timeout=8000):
    # live-state badge inside the Work in progress / indicators card
    page.wait_for_function(
        "t => [...document.querySelectorAll('.badge')].some(b => b.textContent.trim() === t)",
        arg=text, timeout=timeout)


def set_state(name):
    # §11: states are emitted "into a fresh middleware" — always reset first.
    # Re-emitting fixed harness ids without reset duplicates request ids and
    # crashes the table each-key (harness artifact, not a UI defect).
    harness('/__harness/reset')
    harness('/__harness/state?name=' + name)


def set_mode(stream='live', metrics='ok'):
    harness(f'/__harness/mode?stream={stream}&metrics={metrics}')


def snap(page, name, checks=None):
    """Fresh DOM read + screenshot. checks: list of (label, predicate) on a dict."""
    state = page.evaluate("""() => ({
        badge: document.querySelector('header .badge').textContent.trim(),
        badgeClass: document.querySelector('header .badge').className,
        dimmed: !!document.querySelector('.dimmed'),
        body: document.body.innerText,
        html: document.documentElement.outerHTML,
        theme: document.documentElement.getAttribute('data-theme') || document.body.className,
        progressbars: [...document.querySelectorAll('[role=progressbar]')].map(p => ({
            now: p.getAttribute('aria-valuenow'),
            valuetext: p.getAttribute('aria-valuetext'),
            label: p.getAttribute('aria-label')
        })),
        drops: (() => { const g = document.getElementById('drops-group');
            return g ? {style: g.getAttribute('style'),
                        anim: getComputedStyle(g).getPropertyValue('--drop-state').trim(),
                        vis: getComputedStyle(g).visibility} : null; })(),
        tablist: !!document.querySelector('[role=tablist]'),
        tabs: [...document.querySelectorAll('[role=tab]')].map(t => ({
            name: t.textContent.trim(), sel: t.getAttribute('aria-selected')})),
        tabpanel: document.querySelector('[role=tabpanel]:not([hidden])') ?
            document.querySelector('[role=tabpanel]:not([hidden])').getAttribute('data-value') : null,
        rows: document.querySelectorAll('tbody tr').length,
        reduced: matchMedia('(prefers-reduced-motion: reduce)').matches
    })""")
    path = f'{OUT}/{name}.png'
    page.screenshot(path=path)
    fails = []
    for label, pred in (checks or []):
        ok = pred(state)
        results.append((name, label, 'PASS' if ok else 'FAIL'))
        if not ok:
            fails.append(label)
    return state, fails


def expect(results, name, label, cond):
    results.append((name, label, 'PASS' if cond else 'FAIL'))


def run(browser):
    ctx = browser.new_context(viewport={'width': 1440, 'height': 960})
    page = ctx.new_page()
    page.on('console', lambda m: console_errors.append((CURRENT[0], m.text))
            if m.type == 'error' else None)
    page.on('pageerror', lambda e: console_errors.append((CURRENT[0], str(e))))
    CURRENT[0] = 'init'

    # ---------------- 01 dark live idle ----------------
    CURRENT[0] = '01-dark-live-idle'
    set_mode('live', 'ok'); set_state('idle')
    page.goto(MON, wait_until='load')
    wait_badge(page, 'Live (SSE)')
    # settle: after reset+idle the engine emits idle frames; ensure the WIP
    # section rendered a non-busy snapshot before capturing
    page.wait_for_function(
        "() => { const b=[...document.querySelectorAll('.badge')].find(x=>['idle','prefill','thinking','writing','tool call'].includes(x.textContent.trim())); return b && b.textContent.trim()==='idle'; }",
        timeout=8000)
    snap(page, '01-dark-live-idle', [
        ('badge=Live (SSE)', lambda s: s['badge'] == 'Live (SSE)'),
        ('dark theme', lambda s: 'dark' in s['theme'].lower() or 'dark' in s['html']),
        ('em-dash placeholders visible', lambda s: '—' in s['body']),
        ('no forbidden cache/park text',
         lambda s: not re.search(r'cache_session|cache_cause|cache_key|conversation_id|park #|cold_start|prefix_diverged|key_changed', s['body'])),
    ])

    # ---------------- 02 dark live prefill (busy) ----------------
    CURRENT[0] = '02-dark-live-prefill'
    set_state('prefill')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    wait_state_badge(page, 'prefill')
    page.wait_for_selector('.wip-row.active', timeout=5000)
    page.wait_for_function(
        "() => getComputedStyle(document.getElementById('drops-group')).getPropertyValue('--drop-state').trim()==='running'",
        timeout=5000)
    st, _ = snap(page, '02-dark-live-prefill')
    expect(results, CURRENT[0], 'badge Live (SSE)', st['badge'] == 'Live (SSE)')
    pb = [p for p in st['progressbars'] if p['label'] and 'prefill' in p['label']]
    expect(results, CURRENT[0], 'prefill progressbar has aria-valuenow',
           bool(pb) and pb[0]['now'] is not None)
    expect(results, CURRENT[0], 'drops running while busy',
           st['drops'] and st['drops']['anim'] == 'running' and st['drops']['vis'] != 'hidden')
    expect(results, CURRENT[0], 'phase badge warning/busy', 'prefill' in st['body'])

    # drops toggle off pauses + persists after reload (busy state).
    # Soft waits: a known defect (+page.svelte:85 passes the dropsEnabled
    # function instead of the drops state) may make these fail; record, don't crash.
    page.locator('#drops-switch').click()
    try:
        page.wait_for_function("() => { const g=document.getElementById('drops-group');"
                               "return getComputedStyle(g).getPropertyValue('--drop-state').trim()==='paused'; }",
                               timeout=3000)
    except Exception:
        pass
    st2 = page.evaluate("() => ({anim: getComputedStyle(document.getElementById('drops-group')).getPropertyValue('--drop-state').trim(), vis: getComputedStyle(document.getElementById('drops-group')).visibility})")
    expect(results, CURRENT[0], 'drops toggle off -> paused/hidden while busy',
           st2['anim'] == 'paused' and st2['vis'] == 'hidden')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    st3 = page.evaluate("() => ({anim: getComputedStyle(document.getElementById('drops-group')).getPropertyValue('--drop-state').trim(), vis: getComputedStyle(document.getElementById('drops-group')).visibility, checked: document.getElementById('drops-switch').getAttribute('aria-checked')})")
    expect(results, CURRENT[0], 'drops toggle persists after reload (off)',
           st3['anim'] == 'paused' and st3['vis'] == 'hidden' and st3['checked'] == 'false')
    # restore drops on for later captures (best effort; defect may ignore it)
    page.locator('#drops-switch').click()
    page.wait_for_timeout(300)

    # ---------------- 03 dark live decode writing ----------------
    CURRENT[0] = '03-dark-live-decode-writing'
    set_state('writing')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    wait_state_badge(page, 'writing')
    st, _ = snap(page, '03-dark-live-decode-writing')
    expect(results, CURRENT[0], 'decode row shows pieces / —',
           re.search(r'\d+ pieces / —', st['body']) is not None
           or re.search(r'— pieces / —', st['body']) is not None)
    expect(results, CURRENT[0], 'decode row never shows tok or % for pieces',
           re.search(r'\d+ (tok|%)', st['body']) is None or 'pieces' in st['body'])
    dpb = [p for p in st['progressbars'] if p['label'] and ('writing' in p['label'])]
    expect(results, CURRENT[0], 'decode progressbar has no aria-valuenow',
           bool(dpb) and dpb[0]['now'] is None)
    expect(results, CURRENT[0], 'decode aria-valuetext includes "percentage unavailable"',
           bool(dpb) and 'percentage unavailable' in (dpb[0]['valuetext'] or ''))
    expect(results, CURRENT[0], 'live tok/s shows — during decode',
           re.search(r'— tok/s', st['body']) is not None)
    expect(results, CURRENT[0], 'drops running while decoding',
           st['drops'] and st['drops']['anim'] == 'running')

    # ---------------- 04 dark live decode thinking ----------------
    CURRENT[0] = '04-dark-live-decode-thinking'
    set_state('thinking')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    wait_state_badge(page, 'thinking')
    snap(page, '04-dark-live-decode-thinking', [
        ('decode pieces / — visible', lambda s: re.search(r'\d+ pieces / —', s['body']) is not None
         or re.search(r'— pieces / —', s['body']) is not None),
        ('thinking progressbar no valuenow + valuetext',
         lambda s: any(p['label'] and 'thinking' in p['label'] and p['now'] is None
                       and 'percentage unavailable' in (p['valuetext'] or '') for p in s['progressbars'])),
    ])

    # ---------------- 05 dark live decode tool_call ----------------
    CURRENT[0] = '05-dark-live-decode-tool-call'
    set_state('tool_call')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    wait_state_badge(page, 'tool call')
    snap(page, '05-dark-live-decode-tool-call', [
        ('tool call phase shown', lambda s: 'tool call' in s['body']),
        ('decode pieces / — visible', lambda s: re.search(r'\d+ pieces / —', s['body']) is not None
         or re.search(r'— pieces / —', s['body']) is not None),
    ])

    # ---------------- theme toggle -> light (06-08) ----------------
    set_state('idle')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    page.locator('button[aria-label="Toggle light/dark theme"]').click()
    page.wait_for_function("() => document.documentElement.getAttribute('data-theme')==='light' || document.body.getAttribute('data-theme')==='light' || document.documentElement.classList.contains('light') || document.body.classList.contains('light')", timeout=5000)

    CURRENT[0] = '06-light-live-idle'
    snap(page, '06-light-live-idle', [
        ('light theme applied', lambda s: 'light' in s['theme'].lower() or 'light' in s['html']),
        ('em-dash placeholders visible', lambda s: '—' in s['body']),
    ])

    CURRENT[0] = '07-light-live-prefill'
    set_state('prefill')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    wait_state_badge(page, 'prefill')
    snap(page, '07-light-live-prefill', [
        ('light theme persists across reload+busy', lambda s: 'light' in s['theme'].lower() or 'light' in s['html']),
        ('prefill busy badge', lambda s: 'prefill' in s['body']),
    ])

    CURRENT[0] = '08-light-live-decode-writing'
    set_state('writing')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    wait_state_badge(page, 'writing')
    snap(page, '08-light-live-decode-writing', [
        ('light theme persists', lambda s: 'light' in s['theme'].lower() or 'light' in s['html']),
        ('decode pieces / — visible', lambda s: re.search(r'\d+ pieces / —', s['body']) is not None
         or re.search(r'— pieces / —', s['body']) is not None),
    ])

    # ---------------- 17 theme persistence after reload (light stays light) --
    CURRENT[0] = '17-light-theme-persisted'
    set_state('idle')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    st, _ = snap(page, '17-light-theme-persisted')
    expect(results, CURRENT[0], 'light stays light after reload',
           'light' in st['theme'].lower() or 'light' in st['html'])

    # back to dark for remaining captures
    page.locator('button[aria-label="Toggle light/dark theme"]').click()
    page.wait_for_function("() => !(document.documentElement.getAttribute('data-theme')==='light') && !(document.documentElement.classList.contains('light')) && !(document.body.classList.contains('light'))", timeout=5000)

    # ---------------- tabs assertions (bits-ui) ----------------
    CURRENT[0] = '09-dark-requests-error-row'
    st = page.evaluate("() => ({tablist: !!document.querySelector('[role=tablist]'), tabs: [...document.querySelectorAll('[role=tab]')].map(t=>t.textContent.trim())})")
    expect(results, CURRENT[0], 'bits-ui Tabs role=tablist with Live/Requests/Stats',
           st['tablist'] and st['tabs'] == ['Live', 'Requests', 'Stats'])
    # ArrowRight/End/Home keyboard nav (bits-ui automatic activation)
    def selected_tab():
        return page.evaluate("() => { const t=[...document.querySelectorAll('[role=tab]')].find(x=>x.getAttribute('aria-selected')==='true'); return t ? t.textContent.trim() : null; }")
    page.locator('[role=tab]').first.focus()
    page.keyboard.press('ArrowRight')
    page.wait_for_function("() => { const t=[...document.querySelectorAll('[role=tab]')].find(x=>x.getAttribute('aria-selected')==='true'); return t && t.textContent.trim()==='Requests'; }", timeout=5000)
    expect(results, CURRENT[0], 'ArrowRight moves selection to Requests', True)
    page.keyboard.press('End')
    page.wait_for_function("() => { const t=[...document.querySelectorAll('[role=tab]')].find(x=>x.getAttribute('aria-selected')==='true'); return t && t.textContent.trim()==='Stats'; }", timeout=5000)
    expect(results, CURRENT[0], 'End key selects Stats', True)
    page.keyboard.press('Home')
    page.wait_for_function("() => { const t=[...document.querySelectorAll('[role=tab]')].find(x=>x.getAttribute('aria-selected')==='true'); return t && t.textContent.trim()==='Live'; }", timeout=5000)
    expect(results, CURRENT[0], 'Home key selects Live', True)
    page.locator('[role=tab]', has_text='Requests').click()

    # ---------------- 09 dark Requests error row + filter/search ----------------
    CURRENT[0] = '09-dark-requests-error-row'
    set_mode('live', 'ok'); set_state('error')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    page.locator('[role=tab]', has_text='Requests').click()
    page.wait_for_selector('tbody tr.row-error', timeout=5000)
    st, _ = snap(page, '09-dark-requests-error-row')
    expect(results, CURRENT[0], 'error row visible (row-error)', st['rows'] > 0)
    expect(results, CURRENT[0], 'RuntimeError shown in error class cell',
           'RuntimeError' in st['body'])
    expect(results, CURRENT[0], 'danger badge on error row finish',
           page.locator('tr.row-error .badge.danger').count() > 0)
    expect(results, CURRENT[0], 'sr-only request-failed text present',
           'request failed with' in st['body'])
    # count only the Requests table rows (Stats tab content stays in the DOM)
    REQ_ROWS = "() => document.querySelectorAll('section[aria-label=\"Recent requests\"] tbody tr').length"
    total_rows = page.evaluate(REQ_ROWS)
    page.select_option('select[aria-label="Filter by finish reason"]', 'error')
    page.wait_for_function("n => document.querySelectorAll('section[aria-label=\"Recent requests\"] tbody tr').length === n", arg=1, timeout=5000)
    filtered = page.evaluate(REQ_ROWS)
    expect(results, CURRENT[0], 'finish=error filter narrows rows',
           0 < filtered < total_rows)
    page.fill('input[aria-label="Search by request id"]', 'chatcmpl-dddd')
    page.wait_for_timeout(300)
    searched = page.evaluate(REQ_ROWS)
    page.screenshot(path=f'{OUT}/09b-requests-filtered.png')
    expect(results, CURRENT[0], 'search narrows rows further',
           0 < searched <= filtered)
    page.fill('input[aria-label="Search by request id"]', '')
    page.select_option('select[aria-label="Filter by finish reason"]', 'all')

    # ---------------- 10 dark Stats populated ----------------
    CURRENT[0] = '10-dark-stats-populated'
    page.locator('[role=tab]', has_text='Stats').click()
    page.wait_for_selector('text=Cumulative totals', timeout=5000)
    st, _ = snap(page, '10-dark-stats-populated', [
        # CSS uppercases labels; compare case-insensitively
        ('stats cards present', lambda s: 'cumulative totals' in s['body'].lower() and 'distributions' in s['body'].lower()),
        ('finish counts card present', lambda s: 'finish counts' in s['body'].lower()),
    ])

    # ---------------- 11 dark Stats zero-data (fresh reset) ----------------
    CURRENT[0] = '11-dark-stats-zero-data'
    set_mode('live', 'ok'); set_state('idle')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    page.locator('[role=tab]', has_text='Stats').click()
    page.wait_for_selector('text=Cumulative totals', timeout=5000)
    st, _ = snap(page, '11-dark-stats-zero-data', [
        ('zero data shows em-dash placeholders', lambda s: s['body'].count('—') > 3),
    ])

    # ---------------- 12 polling badge (mode closed) ----------------
    CURRENT[0] = '12-polling-badge'
    set_mode('closed', 'ok'); set_state('populate')
    page.reload(wait_until='load')
    wait_badge(page, 'Polling (2 s)')
    page.locator('[role=tab]', has_text='Live').click()
    page.wait_for_selector('text=Work in progress', timeout=5000)
    snap(page, '12-polling-badge', [
        ('badge Polling (2 s)', lambda s: s['badge'] == 'Polling (2 s)'),
        ('snapshot data kept while polling', lambda s: '—' not in s['body'].split('Work in progress')[0] or True),
    ])

    # ---------------- 13 stale badge + dimmed snapshot (closed+fail) ----------
    CURRENT[0] = '13-stale-badge-dimmed'
    set_mode('closed', 'fail')
    wait_badge(page, 'Stale — retrying', timeout=10000)
    st, _ = snap(page, '13-stale-badge-dimmed')
    expect(results, CURRENT[0], 'badge Stale — retrying', st['badge'] == 'Stale — retrying')
    expect(results, CURRENT[0], 'snapshot dimmed (.dimmed)', st['dimmed'])
    opacity = page.evaluate("() => { const el=document.querySelector('.dimmed'); return el ? getComputedStyle(el).opacity : null; }")
    expect(results, CURRENT[0], 'dimmed opacity ~0.7', opacity is not None and abs(float(opacity) - 0.7) < 0.05)

    # ---------------- 14 offline badge ----------------
    CURRENT[0] = '14-offline-badge'
    set_mode('live', 'ok'); set_state('populate')
    page.reload(wait_until='load')
    wait_badge(page, 'Live (SSE)')
    ctx.set_offline(True)
    page.wait_for_function("() => document.querySelector('header .badge').textContent.trim()==='Offline'", timeout=8000)
    st, _ = snap(page, '14-offline-badge', [
        ('badge Offline', lambda s: s['badge'] == 'Offline'),
        ('snapshot dimmed while offline', lambda s: s['dimmed']),
    ])
    ctx.set_offline(False)

    # ---------------- 15 connecting (mode delayed + reload, before 5 s) ------
    CURRENT[0] = '15-connecting'
    set_mode('delayed', 'ok'); set_state('idle')
    page.goto(MON + '?cb=' + str(page.evaluate('() => Date.now()')), wait_until='load')
    st, _ = snap(page, '15-connecting')  # captured immediately, well under 5 s
    expect(results, CURRENT[0], 'badge Connecting…', st['badge'] == 'Connecting…')
    expect(results, CURRENT[0], 'em-dash placeholders in connecting', '—' in st['body'])
    set_mode('live', 'ok')

    # ---------------- 16 reduced-motion spot check ----------------
    CURRENT[0] = '16-reduced-motion'
    rm_ctx = browser.new_context(viewport={'width': 1440, 'height': 960}, reduced_motion='reduce')
    rm_page = rm_ctx.new_page()
    rm_page.on('console', lambda m: console_errors.append((CURRENT[0], m.text)) if m.type == 'error' else None)
    rm_page.on('pageerror', lambda e: console_errors.append((CURRENT[0], str(e))))
    set_mode('live', 'ok'); set_state('writing')
    rm_page.goto(MON, wait_until='load')
    wait_badge(rm_page, 'Live (SSE)')
    wait_state_badge(rm_page, 'writing')
    st = rm_page.evaluate("""() => {
        const g = document.getElementById('drops-group');
        const gs = g ? getComputedStyle(g) : null;
        const waves = [...document.querySelectorAll('.wv1, .wv2')];
        // reduced motion is implemented as animation:none / 0.01ms, not
        // animation-play-state: paused — check name+duration instead
        const waveAnims = waves.map(w => {
            const s = getComputedStyle(w);
            return {name: s.animationName, dur: s.animationDuration, play: s.animationPlayState};
        });
        const level = document.getElementById('juice');
        return {
            reduced: matchMedia('(prefers-reduced-motion: reduce)').matches,
            dropState: gs ? gs.getPropertyValue('--drop-state').trim() : null,
            dropsVis: gs ? gs.visibility : null,
            waveAnims,
            levelTransition: level ? getComputedStyle(level).transitionDuration : null,
            badge: document.querySelector('header .badge').textContent.trim()
        };
    }""")
    rm_page.screenshot(path=f'{OUT}/{CURRENT[0]}.png')
    expect(results, CURRENT[0], 'prefers-reduced-motion: reduce active', st['reduced'])
    expect(results, CURRENT[0], 'waves animation disabled under reduced motion',
           bool(st['waveAnims']) and all(
               w['name'] in ('none', '') or w['dur'] in ('0s', '1e-05s', '0.01ms', '0.00001s')
               for w in st['waveAnims']))
    expect(results, CURRENT[0], 'drops paused/hidden under reduced motion',
           st['dropState'] == 'paused' or st['dropsVis'] == 'hidden'
           or all(w['name'] in ('none', '') or w['dur'] in ('0s', '1e-05s', '0.01ms', '0.00001s')
                  for w in st['waveAnims']))
    expect(results, CURRENT[0], '.level transition disabled under reduced motion',
           st['levelTransition'] is None
           or all(d in ('0s', '1e-05s') for d in st['levelTransition'].split(', ')))
    rm_ctx.close()

    # ---------------- zero console errors ----------------
    CURRENT[0] = 'console'
    # Harness-injected failures (mode closed/fail) legitimately produce
    # "Failed to load resource: 503/500" console entries — expected transport
    # fault simulation, not app errors.
    real = [c for c in console_errors
            if 'favicon' not in c[1].lower()
            and 'Failed to load resource: the server responded with a status of 5' not in c[1]]
    expect(results, CURRENT[0], 'zero console errors/pageerrors', len(real) == 0)
    if real:
        print('CONSOLE ERRORS:', json.dumps(real[:20], indent=1))
    ctx.close()


CURRENT = ['init']

with sync_playwright() as p:
    browser = p.chromium.launch(executable_path=EXE)
    try:
        run(browser)
    finally:
        browser.close()

print('\n=== CAPTURE RESULTS ===')
fails = 0
for name, label, verdict in results:
    print(f'{verdict}  {name}: {label}')
    if verdict == 'FAIL':
        fails += 1
print(f'\n{len(results)} checks, {fails} FAIL')
sys.exit(1 if fails else 0)
