/**
 * dashboard-dom-selftest.js - drives the dashboard page's controls from inside
 * a real browser and writes a verdict into the DOM (T565).
 *
 * The stub server (dashboard-stub-server.js) appends one <script> tag pointing
 * here to the REAL page bytes, so nothing in scripts/task-dashboard.page.html
 * knows this file exists: a green run is evidence about the shipped page, not
 * about test code embedded in it.
 *
 * Output, read back by test/win32/dashboard-dom.ps1 via `msedge --dump-dom`:
 *   <div id="domselftest">
 *     <div>CHECK PASS C1 the shell renders</div>
 *     <div>CHECK FAIL C3 ... -- detail</div>
 *     ...
 *     <div>T565-DOM-SELFTEST PASS</div>   (or "N FAIL")
 *   </div>
 * plus the same verdict in <title>. Detail text is ASCII and carries no angle
 * brackets or ampersands, so the dumped HTML needs no unescaping.
 *
 * Every check is written so that a control that silently stops working fails
 * it: a click is asserted by the REQUEST it produced (recorded by the stub and
 * read back over /api/_posted), not only by what the DOM says afterwards.
 */
(function () {
  'use strict';

  var results = [];
  var errors = [];
  window.addEventListener('error', function (e) { errors.push(e.message || 'error'); });
  window.addEventListener('unhandledrejection', function (e) {
    errors.push('unhandled rejection: ' + ((e.reason && e.reason.message) || e.reason));
  });

  function check(name, ok, detail) {
    results.push({ name: name, ok: !!ok, detail: clean(detail) });
  }
  function clean(s) {
    return String(s == null ? '' : s).replace(/[<>&]/g, ' ').replace(/\s+/g, ' ').slice(0, 200);
  }

  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }

  /* Polls rather than waits a fixed delay: under a virtual-time budget the
     task queue runs at its own pace, and a fixed sleep is the classic way to
     turn a working page into a flaky test. */
  function waitFor(fn, label, tries) {
    tries = tries || 100;
    return new Promise(function (resolve) {
      var n = 0;
      var t = setInterval(function () {
        var v;
        try { v = fn(); } catch (e) { v = null; }
        if (v || ++n >= tries) { clearInterval(t); resolve(v || null); }
      }, 100);
    });
  }

  function posted() {
    return fetch('/api/_posted', { cache: 'no-store' }).then(function (r) { return r.json(); });
  }
  /* "Nothing was posted" cannot be waited FOR - it can only be settled for.
     A bounded settle is the honest shape: give the click every chance to fire
     a request, then read the recorder once. */
  function postsAfter(ms) { return sleep(ms).then(posted); }

  /* Waits until the recorder has at least n posts (or gives up), so a check
     about a click never races the fetch the click started. */
  function untilPosts(n) {
    return new Promise(function (resolve) {
      var tries = 0;
      var step = function () {
        posted().then(function (p) {
          if (p.length >= n || ++tries >= 100) return resolve(p);
          setTimeout(step, 100);
        }).catch(function () {
          if (++tries >= 100) return resolve([]);
          setTimeout(step, 100);
        });
      };
      step();
    });
  }

  function byText(sel, text, root) {
    var all = (root || document).querySelectorAll(sel);
    for (var i = 0; i < all.length; i++) {
      if ((all[i].textContent || '').indexOf(text) >= 0) return all[i];
    }
    return null;
  }

  /** The card (decision or blocked task) whose .dec-id is exactly `id`. */
  function cardFor(id) {
    var all = document.querySelectorAll('.dec');
    for (var i = 0; i < all.length; i++) {
      var idEl = all[i].querySelector('.dec-id');
      if (idEl && idEl.textContent.trim() === id) return all[i];
    }
    return null;
  }

  /** The in-flight row for `id`. */
  function rowFor(id) {
    var all = document.querySelectorAll('.att-row.in_progress');
    for (var i = 0; i < all.length; i++) {
      var idEl = all[i].querySelector('.dec-id');
      if (idEl && idEl.textContent.trim() === id) return all[i];
    }
    return null;
  }

  function lastPost(p) { return p.length ? p[p.length - 1] : null; }

  /* The page ignores a click while a request is in flight (state.busy), and it
     clears that flag only after the refresh the request triggered. A test that
     clicks the next button too early sees a working control do nothing. */
  function idle() { return waitFor(function () { return !state.busy; }, 'idle'); }

  function finish() {
    var bad = results.filter(function (r) { return !r.ok; }).length;
    var verdict = 'T565-DOM-SELFTEST ' + (bad === 0 ? 'PASS' : bad + ' FAIL');
    var host = document.createElement('div');
    host.id = 'domselftest';
    results.forEach(function (r) {
      var d = document.createElement('div');
      d.textContent = 'CHECK ' + (r.ok ? 'PASS' : 'FAIL') + ' ' + r.name +
        (r.ok || !r.detail ? '' : ' -- ' + r.detail);
      host.appendChild(d);
    });
    var v = document.createElement('div');
    v.textContent = verdict;
    host.appendChild(v);
    document.body.appendChild(host);
    document.title = verdict;
  }

  /* --- the run ------------------------------------------------------------ */

  function run() {
    return waitFor(function () { return window.state && state.data; }, 'data')
      .then(function (ok) {
        check('C1 the page loads its data and renders a view', !!ok &&
          document.querySelector('#view').children.length > 0,
          'view host is empty - the page threw before rendering');
        check('C2 the shell reports no server error', !document.querySelector('#err .err'),
          document.querySelector('#err') ? document.querySelector('#err').textContent : '');
        check('C3 the nav offers every view', document.querySelectorAll('#nav button').length === 5,
          'got ' + document.querySelectorAll('#nav button').length + ' nav buttons');

        /* --- the two-step unblock (T564) --------------------------------- */
        var card = cardFor('TX901');
        var btn = card ? byText('button', 'Mark unblocked', card) : null;
        check('C4 a blocked task renders with a Mark unblocked button', !!btn,
          card ? 'card rendered but no such button' : 'no card for TX901');
        check('C5 that button is the card primary action',
          !!btn && btn.className.indexOf('primary') >= 0, btn ? btn.className : '');
        if (!btn) return;
        btn.click();
        return postsAfter(600).then(function (p) {
          check('C6 the first click ARMS instead of acting',
            p.length === 0, 'it posted ' + p.length + ' request(s) on the first click');
          check('C7 arming re-reads the block condition back at you',
            btn.textContent.indexOf('Yes') >= 0 && btn.className.indexOf('danger') >= 0,
            'button reads "' + btn.textContent + '" class "' + btn.className + '"');
          var toastEl = document.querySelector('#toast');
          check('C8 arming names what the task is blocked until',
            !!toastEl && toastEl.textContent.indexOf('flip the Windows sign-in setting') >= 0,
            toastEl ? toastEl.textContent : 'no toast');
          btn.click();
          return untilPosts(1);
        }).then(function (p) {
          var last = lastPost(p);
          check('C9 the second click puts the task back in the queue',
            !!last && last.url === '/api/status' && last.body.id === 'TX901' && last.body.status === 'todo',
            last ? last.url + ' ' + JSON.stringify(last.body) : 'nothing was posted');
        });
      })
      .then(function () {
        /* --- the armed watch gets a different control -------------------- */
        return waitFor(function () { return cardFor('TX902'); }, 'watch card').then(function (card) {
          var btn = card ? byText('button', 'Reopen anyway', card) : null;
          check('C10 an armed watch offers Reopen anyway, not Mark unblocked', !!btn,
            card ? 'card rendered but no Reopen anyway button' : 'no card for TX902');
          check('C11 that control is deliberately not the primary action',
            !!btn && btn.className.indexOf('primary') < 0, btn ? btn.className : '');
          check('C12 an armed watch is labelled as one',
            !!card && (card.textContent || '').indexOf('Armed watch') >= 0);
        });
      })
      .then(function () {
        /* --- the stale reset --------------------------------------------- */
        return idle().then(function () {
          return waitFor(function () { return rowFor('TX903'); }, 'stale row');
        }).then(function (row) {
          var btn = row ? byText('button', 'Reset to to-do', row) : null;
          check('C13 a stale in-progress task offers a reset', !!btn,
            row ? 'row rendered but no reset button' : 'no in-flight row for TX903');
          check('C14 the row says why it is offering that',
            !!row && (row.textContent || '').indexOf('abandoned') >= 0);
          if (!btn) return null;
          btn.click();
          return untilPosts(2).then(function (p) {
            var last = lastPost(p);
            check('C15 resetting a stale task posts it back to to-do',
              !!last && last.url === '/api/status' && last.body.id === 'TX903' && last.body.status === 'todo',
              last ? last.url + ' ' + JSON.stringify(last.body) : 'nothing was posted');
          });
        });
      })
      .then(function () {
        /* --- decisions ---------------------------------------------------- */
        return idle().then(function () {
          return waitFor(function () { return cardFor('DX90'); }, 'decision card');
        }).then(function (card) {
          check('C16 an open decision renders its card', !!card, 'no card for DX90');
          if (!card) return null;
          var opts = card.querySelectorAll('button.opt');
          check('C17 the decision lists its options', opts.length === 2, 'got ' + opts.length);
          check('C18 the recommended option is first and flagged',
            opts.length > 0 && opts[0].className.indexOf('recommended') >= 0,
            opts.length ? opts[0].className : '');
          var noteBtn = byText('button', 'Resolve with note', card);
          check('C19 the card offers a resolve-with-note button', !!noteBtn);
          if (!noteBtn) return null;
          // An empty note with no option picked must NOT resolve anything.
          noteBtn.click();
          return postsAfter(600).then(function (p) {
            check('C20 resolving with neither an option nor a note posts nothing',
              p.length === 2, 'post count went to ' + p.length);
            var toastEl = document.querySelector('#toast');
            check('C21 and it says what is missing',
              !!toastEl && toastEl.textContent.indexOf('Pick an option') >= 0,
              toastEl ? toastEl.textContent : 'no toast');
            opts[0].click();
            return untilPosts(3);
          }).then(function (p) {
            var last = lastPost(p);
            check('C22 picking an option resolves the decision with that answer',
              !!last && last.url === '/api/resolve' && last.body.id === 'DX90' && last.body.answer === 'fade',
              last ? last.url + ' ' + JSON.stringify(last.body) : 'nothing was posted');
          });
        });
      })
      .then(function () {
        /* --- the tasks view: filter, then open a row ---------------------- */
        go('tasks');
        return waitFor(function () {
          var b = document.querySelector('#tbody');
          return b && b.children.length ? b : null;
        }, 'task rows').then(function (body) {
          check('C23 the tasks view renders rows', !!body && body.children.length > 0);
          if (!body) return null;
          var all = body.children.length;
          var input = document.querySelector('input[type=search]');
          check('C24 the tasks view has a search box', !!input);
          if (!input) return null;
          input.value = 'TX903';
          input.dispatchEvent(new Event('input', { bubbles: true }));
          var narrowed = document.querySelector('#tbody').children.length;
          check('C25 searching narrows the table to the match',
            narrowed === 1 && narrowed < all, 'got ' + narrowed + ' of ' + all + ' rows');
          if (narrowed !== 1) return null;
          document.querySelector('#tbody').children[0].click();
          return waitFor(function () {
            var d = document.querySelector('dialog.taskdlg');
            return d && d.open && (d.textContent || '').indexOf('Fixture task') >= 0 ? d : null;
          }, 'task dialog').then(function (dlg) {
            check('C26 clicking a row opens the task dialog with its body loaded', !!dlg,
              'no open dialog carrying the fetched body');
            if (!dlg) return null;
            dlg.close();
            return waitFor(function () { return !document.querySelector('dialog.taskdlg'); }, 'dialog gone')
              .then(function (gone) {
                check('C27 closing the dialog removes it from the DOM', !!gone,
                  'a closed dialog is still in the document');
                // Put the table back, so the later views are not filtered.
                var i2 = document.querySelector('input[type=search]');
                if (i2) { i2.value = ''; i2.dispatchEvent(new Event('input', { bubbles: true })); }
              });
          });
        });
      })
      .then(function () {
        /* --- a task a person reported is marked, and filterable (T1322) ---- */
        go('activity');
        return waitFor(function () { return rowFor('TX903'); }, 'reported in-flight row').then(function (row) {
          check('C49 an in-flight task a user reported carries the user-report chip',
            !!row && !!row.querySelector('.tag.ureport'), row ? 'row has no .ureport chip' : 'no row for TX903');
          var plain = cardFor('TX901');
          check('C50 a task nobody reported carries no such chip',
            !!plain && !plain.querySelector('.tag.ureport'), plain ? 'TX901 card shows the chip' : 'no card for TX901');
          go('tasks');
          return waitFor(function () {
            var b = document.querySelector('#tbody');
            return b && b.children.length ? b : null;
          }, 'task rows');
        }).then(function (body) {
          if (!body) { check('C51 the tasks table marks the reported row', false, 'no rows'); return null; }
          var idOf = function (tr) { return tr.children[1] ? tr.children[1].textContent.trim() : ''; };
          var rows = function () { return Array.prototype.slice.call(document.querySelector('#tbody').children); };
          var find = function (id) { return rows().filter(function (tr) { return idOf(tr) === id; })[0] || null; };
          var r903 = find('TX903'), r901 = find('TX901');
          check('C51 the tasks table marks the reported row and only that one',
            !!r903 && !!r903.querySelector('.tag.ureport') && !!r901 && !r901.querySelector('.tag.ureport'),
            'TX903 chip=' + !!(r903 && r903.querySelector('.tag.ureport')) + ' TX901 chip=' + !!(r901 && r901.querySelector('.tag.ureport')));
          var all = rows().length;
          var origin = document.querySelector('select[aria-label="Any origin"]');
          check('C52 the tasks view has an origin filter', !!origin);
          if (!origin) return null;
          origin.value = 'user';
          origin.dispatchEvent(new Event('change', { bubbles: true }));
          var only = rows();
          check('C53 "Reported by a user" keeps only reported tasks',
            only.length > 0 && only.length < all && !!find('TX903') && !find('TX901') &&
              only.every(function (tr) { return !!tr.querySelector('.tag.ureport'); }),
            'got ' + only.length + ' of ' + all + ' rows');
          origin = document.querySelector('select[aria-label="Any origin"]');
          origin.value = 'loop';
          origin.dispatchEvent(new Event('change', { bubbles: true }));
          var rest = rows();
          check('C54 "Not a user report" leaves every reported task out',
            rest.length > 0 && !find('TX903') && !!find('TX901') &&
              rest.every(function (tr) { return !tr.querySelector('.tag.ureport'); }),
            'got ' + rest.length + ' of ' + all + ' rows');
          origin = document.querySelector('select[aria-label="Any origin"]');
          origin.value = '';
          origin.dispatchEvent(new Event('change', { bubbles: true }));
          var back = find('TX903');
          if (!back) { check('C55 the task dialog of a reported task carries the chip', false, 'filter did not reset'); return null; }
          back.click();
          return waitFor(function () {
            var d = document.querySelector('dialog.taskdlg');
            return d && d.open ? d : null;
          }, 'reported task dialog').then(function (dlg) {
            check('C55 the task dialog of a reported task carries the chip',
              !!dlg && !!dlg.querySelector('.td-head .tag.ureport'), dlg ? 'no chip in the dialog head' : 'no dialog');
            if (dlg) dlg.close();
            return waitFor(function () { return !document.querySelector('dialog.taskdlg'); }, 'dialog gone');
          });
        });
      })
      .then(function () {
        /* --- the other two views render at all ---------------------------- */
        go('data');
        return waitFor(function () {
          return document.querySelectorAll('#view svg').length > 0;
        }, 'charts').then(function (ok) {
          check('C28 the data view draws its charts', !!ok,
            'no svg under the view host - a chart function threw');
          go('digest');
          return waitFor(function () {
            var b = document.querySelector('#view .digest-body, #view .empty');
            return b && (b.textContent || '').trim().length > 0 ? b : null;
          }, 'digest');
        }).then(function (ok) {
          check('C29 the digest view renders its body', !!ok, 'digest host is empty');
        });
      })
      .then(function () {
        /* --- the Reviews view (T1182) ------------------------------------- */
        var navBtn = byText('#nav button', 'Reviews');
        var badge = navBtn && navBtn.querySelector('.badge');
        check('C42 the nav has a Reviews entry badged with the open-PR count',
          !!badge && badge.textContent === '2', navBtn ? navBtn.textContent : 'no Reviews button');
        if (navBtn) navBtn.click();
        return waitFor(function () {
          return document.querySelectorAll('#view .pr').length === 2 ? true : null;
        }, 'pr cards').then(function (ok) {
          check('C43 every open PR is a card, the one needing a turn first', !!ok &&
            document.querySelectorAll('#view .pr')[0].textContent.indexOf('#91') >= 0,
            document.querySelectorAll('#view .pr').length + ' cards');
          var good = byText('#view .pr', '#90');
          var bad = byText('#view .pr', '#91');
          var does = good && good.querySelector('.pr-does');
          check('C44 what it does is in plain words, not a commit list',
            !!does && does.textContent.indexOf('fades it out instead of making it vanish') >= 0,
            does ? does.textContent : 'no .pr-does');
          var steps = good ? good.querySelectorAll('.pr-test li') : [];
          check('C45 what to test is a checklist of the PR\'s own steps',
            steps.length === 2 && steps[0].textContent === 'collapse a banner and watch it fade', steps.length + ' steps');
          check('C46 a PR that never said what to test, or what it does, says so',
            !!bad && !!bad.querySelector('.pr-test-none') && !!bad.querySelector('.pr-does.muted') &&
            bad.textContent.indexOf('checks failing: build-test') >= 0, bad ? bad.textContent : 'no #91 card');
          var inside = good && good.querySelector('details');
          check('C47 what is inside is collapsed until asked for, and names its size',
            !!inside && !inside.open && inside.textContent.indexOf('2 commits, 2 files') >= 0,
            inside ? inside.textContent : 'no details');
          if (!inside) return null;
          inside.querySelector('summary').click();
          // The 5-second poll re-renders the whole view; an expanded section
          // that snaps shut under the reader is the bug this guards.
          return sleep(150).then(function () {
            renderView();
            var again = byText('#view .pr', '#90');
            var d2 = again && again.querySelector('details');
            check('C48 an expanded section survives the re-render, with the commits and files inside',
              !!d2 && d2.open && d2.textContent.indexOf('banner: fade on collapse') >= 0 &&
              d2.textContent.indexOf('test/win32/banner-fade.ps1') >= 0, d2 ? d2.textContent : 'gone');
          });
        }).then(function () {
          go('activity');
          return sleep(200);
        });
      })
      .then(function () {
        /* --- the blocked bar (T1484) -------------------------------------- */
        /* Asserted with no interaction at all: the whole point is that a
           person who only WALKS PAST the screen learns the loop is stopped. */
        var bar = document.querySelector('#blockbar.blockbar');
        var txt = bar ? (bar.textContent || '') : '';
        check('C31 a blocked loop announces itself without anybody clicking', !!bar,
          'no #blockbar.blockbar in the document');
        check('C32 the bar says the loop is stopped and why, in plain words',
          txt.indexOf('The loop is stopped') >= 0 && txt.indexOf('usage limit') >= 0, txt);
        check('C33 the bar quotes the message and says when it clears',
          txt.indexOf('monthly spend limit') >= 0 && txt.indexOf('2026-09-12 01:00') >= 0, txt);
        // The bars share one sticky host since T931, which is itself a child of
        // <body> - outside every view either way.
        check('C34 the bar is on every view, not just the one it was rendered under',
          bar !== null && !bar.closest('#view') && bar.parentNode.parentNode === document.body);

        /* --- the sign-in bar (T931) -------------------------------------- */
        var sb = document.querySelector('#bootbar.bootbar');
        var stxt = sb ? (sb.textContent || '') : '';
        check('C36 a box that does not sign itself in says so without anybody clicking', !!sb,
          'no #bootbar.bootbar in the document');
        check('C37 the sign-in bar names the Windows setting that fixes it',
          stxt.indexOf('Sign-in options') >= 0 && stxt.indexOf('automatically finish setting up') >= 0, stxt);
        check('C38 the sign-in bar dates the last outage and what reboots have cost',
          stxt.indexOf('Sep 19') >= 0 && stxt.indexOf('4h 21m') >= 0 && stxt.indexOf('2d 0h') >= 0, stxt);
        check('C39 the sign-in bar stacks under the block bar instead of covering it',
          !!sb && !!bar && sb.parentNode === bar.parentNode && sb.getBoundingClientRect().top >= bar.getBoundingClientRect().bottom - 1);
        var lc = Array.prototype.filter.call(document.querySelectorAll('#view .loop-task'), function (e) {
          return (e.textContent || '').indexOf('Reboots:') === 0;
        })[0];
        check('C40 the loop card totals reboot downtime', !!lc &&
          lc.textContent.indexOf('5 of 7 recorded reboots') >= 0 && lc.textContent.indexOf('2d 0h') >= 0,
          lc ? lc.textContent : 'no Reboots: row in the loop card');

        /* --- one row per loop lane (T1984/T1995) -------------------------- */
        /* The stub serves two lanes until /api/_unblock, then one. */
        var laneEl = function (id) { return document.querySelector('#view [data-lane="' + id + '"]'); };
        var la = laneEl('a'), lb = laneEl('b'), lcn = laneEl('c');
        var latxt = la ? la.textContent : '', lbtxt = lb ? lb.textContent : '', lctxt = lcn ? lcn.textContent : '';
        check('C64 three lanes render one [data-lane] row each',
          document.querySelectorAll('#view [data-lane]').length === 3 && !!la && !!lb && !!lcn,
          document.querySelectorAll('#view [data-lane]').length + ' lane row(s)');
        check('C65 the stopped lane says so, is muted, and marks itself as this one',
          latxt.indexOf('Lane a (this one)') === 0 && latxt.indexOf('stopped by request') >= 0 &&
          latxt.indexOf('no task claimed') >= 0 && latxt.indexOf('supervisor watching') >= 0 &&
          !!la && la.classList.contains('muted'), latxt);
        check('C66 the running lane names its turn and its claimed task by title',
          lbtxt.indexOf('Lane b: running, turn 12') === 0 &&
          lbtxt.indexOf('TX903') >= 0 && lbtxt.indexOf('an in-progress task nobody has touched') >= 0 &&
          lbtxt.indexOf('supervisor down') >= 0 && !!lb && !lb.classList.contains('muted'), lbtxt);
        /* T2228: an OTHER lane whose turn has run 14h is not "running" - the
           same wording the loop card uses for this lane - and lane b, five
           minutes in, is the negative control (C66 above, plus no flag). */
        check('C68 a stalled other lane reads "alive, but not turning" with how long, flagged',
          lctxt.indexOf('Lane c: alive, but not turning, turn 62') === 0 &&
          lctxt.indexOf('no turn has finished in 14h') >= 0 &&
          !!lcn && lcn.getAttribute('data-stalled') === '1' && lcn.classList.contains('lane-stalled') &&
          !!lb && lb.getAttribute('data-stalled') == null && lbtxt.indexOf('(this turn 5m') >= 0, lctxt + ' | ' + lbtxt);
        /* The negative control: the same page, the same render path, a payload
           that is no longer blocked. A bar that cannot go away is worse than
           no bar at all. */
        return fetch('/api/_unblock', { cache: 'no-store' })
          .then(function () { return refresh(true); })
          .then(function () {
            return waitFor(function () {
              return !document.querySelector('#blockbar.blockbar');
            }, 'bar gone');
          })
          .then(function (gone) {
            check('C35 the bar clears itself once the block lifts', !!gone,
              'the bar is still up over an unblocked loop');
            return waitFor(function () {
              return !document.querySelector('#bootbar.bootbar');
            }, 'sign-in bar gone');
          })
          .then(function (gone) {
            check('C41 the sign-in bar clears once a reboot signs in by itself', !!gone,
              'the sign-in bar is still up over a box that revives unattended');
            return waitFor(function () {
              return !document.querySelector('#view [data-lane]');
            }, 'lane rows gone');
          })
          .then(function (gone) {
            check('C67 a single lane renders no lane row - the card already is that lane', !!gone,
              document.querySelectorAll('#view [data-lane]').length + ' lane row(s) over a one-lane payload');
          });
      })
      .then(function () {
        /* --- the timeline pages past the poll's window (T1664) ------------ */
        go('activity');
        var evCount = function () { return document.querySelectorAll('#view .ev').length; };
        var win = state.data.activity.length, total = state.data.activityTotal;
        var heading = byText('#view .card', 'events since');
        check('C56 the timeline heading counts every event, not just the polled window',
          !!heading && heading.textContent.indexOf(total + ' events since') >= 0, heading ? heading.textContent.slice(0, 80) : 'no Timeline card');
        var clicks = 0;
        var more = function () {
          var b = byText('#view .more button', 'more');
          if (!b || evCount() > win || clicks > 10) return Promise.resolve();
          clicks++;
          b.click();
          return waitFor(function () { return !state.actLoading; }, 'page').then(function () { return sleep(50); }).then(more);
        };
        return more().then(function () {
          var older = byText('#view .ev-title', 'Fixture older event 0');
          check('C57 Show more past the polled window fetches older events and renders them',
            evCount() > win && !!older, 'cards=' + evCount() + ' window=' + win + ' clicks=' + clicks);
          return fetch('/api/_activity_reads', { cache: 'no-store' }).then(function (r) { return r.json(); });
        }).then(function (reads) {
          check('C58 the older page was asked for from the end of the window',
            reads.length === 1 && reads[0].from === win, JSON.stringify(reads));
        });
      })
      .then(function () {
        /* --- search reaches a summary the poll does not carry (T1664) ----- */
        go('tasks');
        var input = document.querySelector('#view input[type=search]');
        if (!input) { check('C59 the tasks view has a search box', false, 'no input'); return; }
        input.value = 'ZebraQuokka';
        input.dispatchEvent(new Event('input', { bubbles: true }));
        var hit = function () {
          var rows = document.querySelectorAll('#view .t-row');
          for (var i = 0; i < rows.length; i++) {
            var td = rows[i].querySelectorAll('td')[1];
            if (td && td.textContent.trim() === 'TX901') return rows.length;
          }
          return 0;
        };
        return waitFor(hit, 'search hit', 50).then(function (n) {
          check('C59 a summary-only phrase finds its task through the server search', n === 1,
            'rows matching=' + document.querySelectorAll('#view .t-row').length);
          input.value = '';
          input.dispatchEvent(new Event('input', { bubbles: true }));
        });
      })
      .then(function () {
        /* --- the '#' sort is the loop's queue, not order: alone (T1723) ---- */
        var qc = window.queueCompare;
        if (typeof qc !== 'function') { check('C60 the page defines queueCompare', false, 'missing'); return; }
        var ids = function (list) {
          return list.slice().sort(function (a, b) { return qc(a, b, 'M1'); })
            .map(function (t) { return t.id; }).join(',');
        };
        // Sort-TaskQueue's rules, shape by shape (parity-tasks-seat.ps1 K/K3).
        var got = ids([
          { id: 'T10', priority: 'P2', milestone: null, order: 1 },
          { id: 'T20', priority: 'P1', milestone: null, order: null },
          { id: 'T30', priority: null, milestone: 'M1', order: 1 },
          { id: 'T40', priority: 'P3', milestone: null, order: null }
        ]);
        check('C60 priority outranks order, and untriaged sorts behind P3', got === 'T20,T10,T40,T30', got);
        got = ids([
          { id: 'T5', priority: 'P2', milestone: null, order: 1 },
          { id: 'T900', priority: 'P2', milestone: 'M1', order: null }
        ]);
        check('C61 inside a band an M1 member beats a hand-placed non-member', got === 'T900,T5', got);
        got = ids([
          { id: 'T7', priority: 'P2', milestone: null, order: null },
          { id: 'T50', priority: 'P2', milestone: null, order: 3 },
          { id: 'T60', priority: 'P2', milestone: null, order: 2.5 },
          { id: 'T3', priority: 'P2', milestone: null, order: null }
        ]);
        check('C62 then order, unplaced last, then the id number ascending', got === 'T60,T50,T3,T7', got);
        // Wiring: the default table IS that order.
        go('tasks');
        return waitFor(function () {
          var b = document.querySelector('#tbody');
          return b && b.children.length ? b : null;
        }, 'task rows').then(function (body) {
          var shown = [];
          if (body) for (var i = 0; i < body.children.length; i++) {
            var td = body.children[i].querySelectorAll('td')[1];
            shown.push(td ? td.textContent.trim() : '');
          }
          var byId = {};
          (state.data.tasks || []).forEach(function (t) { byId[t.id] = t; });
          var want = shown.map(function (id) { return byId[id]; }).filter(Boolean)
            .sort(function (a, b) { return qc(a, b); }).map(function (t) { return t.id; });
          check('C63 the default tasks table is sorted by queueCompare',
            state.sort.key === 'order' && shown.length > 1 && shown.join(',') === want.join(','),
            'key=' + state.sort.key + ' shown=' + shown.slice(0, 6).join(',') + ' want=' + want.slice(0, 6).join(','));
        });
      })
      .then(function () {
        // T4515: a poll whose request never answers must give up, or `poll`
        // never re-arms and the page sits on its last data for good. The
        // stalled request is a fetch that never settles unless aborted - a
        // real stalled socket would pause the headless run's virtual clock,
        // so the bound could never fire here. The page's own refresh() runs
        // against it, then the real fetch comes back and a refresh succeeds.
        var realFetch = window.fetch;
        var savedBound = window.POLL_TIMEOUT_MS;
        var stalled = 0;
        window.fetch = function (url, opts) {
          stalled++;
          return new Promise(function (_resolve, reject) {
            var sig = opts && opts.signal;
            if (sig) sig.addEventListener('abort', function () {
              var e = new Error('aborted'); e.name = 'AbortError'; reject(e);
            });
          });
        };
        window.POLL_TIMEOUT_MS = 300;
        var settled = false;
        var p = refresh(false).then(function () { settled = true; });
        return waitFor(function () { return settled; }, 'stalled refresh settles', 50).then(function () {
          var err = (document.querySelector('#err') || {}).textContent || '';
          check('C70 a poll whose request never answers is abandoned at the bound (the chain can re-arm)',
            settled && stalled >= 1 && err.indexOf('no answer in') >= 0, 'settled=' + settled + ' err=' + err);
          window.fetch = realFetch;
          window.POLL_TIMEOUT_MS = savedBound;
          return settled ? p : null;
        }).then(function () { return refresh(false); }).then(function () {
          var err2 = (document.querySelector('#err') || {}).textContent || '';
          check('C71 the next poll after an abandoned one succeeds and clears the error', err2 === '', err2);
        }, function (e) {
          window.fetch = realFetch;
          window.POLL_TIMEOUT_MS = savedBound;
          throw e;
        });
      })
      .then(function () {
        check('C30 nothing threw during the whole run', errors.length === 0, errors.join(' | '));
      })
      .catch(function (e) {
        check('C99 the selftest ran to completion', false, (e && e.message) || String(e));
      })
      .then(finish);
  }

  run();
})();
