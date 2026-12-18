/*
EmuStation Builder
Copyright (C) 2026  Marcel Joachim Kloubert

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

// Glue between htmx and Alpine: confirmation dialogs, toasts, busy state and focus trap.
(function () {
  // toast <msg> [kind] : shows a toast from the client side (kind: ok, error, info).
  function toast(msg, kind) {
    window.dispatchEvent(new CustomEvent("toast", { detail: { value: { msg: msg, kind: kind || "info" } } }));
  }

  // toastValue <detail> : the toast object of a "toast" event. htmx puts an
  // object value of HX-Trigger directly into the event detail and a string
  // value into detail.value. The old plain string form and unknown kinds count
  // as "info".
  window.toastValue = function (d) {
    var v = d && typeof d === "object" && !("msg" in d) && "value" in d ? d.value : d;
    var t = v && typeof v === "object" ? v : { msg: v == null ? "" : String(v) };
    var kind = t.kind === "ok" || t.kind === "error" || t.kind === "info" ? t.kind : "info";
    return { msg: String(t.msg == null ? "" : t.msg), kind: kind, field: typeof t.field === "string" ? t.field : "" };
  };

  // fieldError <src> <name> <msg> : shows msg under the control <name> of the
  // form that sent the request, marks it invalid and moves focus to it.
  window.fieldError = function (src, name, msg) {
    if (!src || !src.closest) return;
    var form = src.tagName === "FORM" ? src : src.closest("form");
    if (!form) return;
    var ctrl = null;
    Array.prototype.some.call(form.elements, function (el) {
      if (el.name === name && !el.disabled) { ctrl = el; return true; }
      return false;
    });
    if (!ctrl) return;
    if (!ctrl.id) ctrl.id = "f-" + Math.random().toString(36).slice(2, 10);
    var id = ctrl.id + "-err";
    var p = document.getElementById(id);
    if (!p) {
      p = document.createElement("p");
      p.id = id;
      p.className = "field-error";
      var anchor = ctrl.closest("label") && ctrl.type !== "radio" && ctrl.type !== "checkbox" ? ctrl : (ctrl.closest("label") || ctrl);
      anchor.insertAdjacentElement("afterend", p);
    }
    p.textContent = msg;
    ctrl.setAttribute("aria-invalid", "true");
    var desc = (ctrl.getAttribute("aria-describedby") || "").split(/\s+/).filter(Boolean);
    if (desc.indexOf(id) < 0) desc.push(id);
    ctrl.setAttribute("aria-describedby", desc.join(" "));
    ctrl.focus();
  };

  // clearFieldError <ctrl> : removes the inline error of one control.
  function clearFieldError(ctrl) {
    if (!ctrl || !ctrl.getAttribute || ctrl.getAttribute("aria-invalid") !== "true") return;
    var id = ctrl.id + "-err";
    var p = document.getElementById(id);
    if (p) p.remove();
    ctrl.removeAttribute("aria-invalid");
    var desc = (ctrl.getAttribute("aria-describedby") || "").split(/\s+/).filter(function (d) { return d && d !== id; });
    if (desc.length) ctrl.setAttribute("aria-describedby", desc.join(" "));
    else ctrl.removeAttribute("aria-describedby");
  }
  document.addEventListener("input", function (evt) { clearFieldError(evt.target); });
  document.addEventListener("change", function (evt) { clearFieldError(evt.target); });
  document.addEventListener("htmx:beforeRequest", function (evt) {
    var el = evt.detail.elt;
    var form = el && el.tagName === "FORM" ? el : null;
    if (form) Array.prototype.forEach.call(form.elements, clearFieldError);
  });

  // Buttons/forms with hx-confirm open the Alpine modal instead of confirm().
  //
  // The dashboard status block is swapped (outerHTML) every 5 s, which detaches
  // the form that asked for confirmation. Two safeguards: polling is paused
  // while the dialog is open (body.confirming, see layout.html), and if the
  // element is nevertheless gone when the user confirms, the request is
  // re-issued with htmx.ajax (original target and form values) instead of silently doing nothing
  // (htmx aborts issueRequest on detached elements).
  // formValues collects the values of the form a confirmation belongs to, so
  // the re-issued request carries them (repeated names become arrays).
  function formValues(elt) {
    var form = elt.tagName === "FORM" ? elt : elt.closest && elt.closest("form");
    var values = {};
    if (!form) return values;
    new FormData(form).forEach(function (v, k) {
      if (typeof v !== "string") return;
      if (k in values) {
        values[k] = [].concat(values[k], v);
      } else {
        values[k] = v;
      }
    });
    return values;
  }

  // isDanger tells if a confirmation comes from a delete action: the element (or the submit
  // button of its form) has the class btn-danger or the attribute data-danger.
  function isDanger(elt) {
    var sel = ".btn-danger, [data-danger]";
    if (elt.matches && elt.matches(sel)) return true;
    if (elt.tagName !== "FORM") return false;
    var btn = elt.querySelector("button[type=submit], button:not([type]), input[type=submit]");
    return !!(btn && btn.matches(sel));
  }

  // confirmLabel <elt> : the verb for the confirm button, from data-confirm-label
  // on the element, its form or the submit button of its form ("" = "Confirm").
  function confirmLabel(elt) {
    var form = elt.tagName === "FORM" ? elt : elt.closest && elt.closest("form");
    var btn = form && form.querySelector("button[type=submit], button:not([type]), input[type=submit]");
    var src = [elt, form, btn].filter(function (e) { return e && e.getAttribute && e.getAttribute("data-confirm-label"); })[0];
    return src ? src.getAttribute("data-confirm-label") : "";
  }

  document.addEventListener("htmx:confirm", function (evt) {
    if (!evt.detail.question) return;
    evt.preventDefault();
    var d = evt.detail, elt = d.elt;
    // Captured now: the element (and its form) may be gone when the user confirms.
    var values = formValues(elt);
    var target = elt.getAttribute("hx-target") || "body";
    var swap = elt.getAttribute("hx-swap") || (target === "body" ? "none" : "outerHTML");
    window.dispatchEvent(new CustomEvent("ask-confirm", {
      detail: {
        message: d.question,
        label: confirmLabel(elt),
        danger: isDanger(elt),
        proceed: function () {
          if (document.body.contains(elt)) {
            d.issueRequest(true);
          } else {
            htmx.ajax(d.verb || "post", d.path, { source: "body", target: target, swap: swap, values: values });
          }
        },
      },
    }));
  });

  // A 409 carrying HX-Force-Dialog is the "game running" dialog: show it.
  document.addEventListener("htmx:beforeSwap", function (evt) {
    var xhr = evt.detail.xhr;
    if (xhr && xhr.status === 409 && xhr.getResponseHeader("HX-Force-Dialog")) {
      evt.detail.shouldSwap = true;
      evt.detail.isError = false;
      evt.detail.target = document.getElementById("modal-slot");
    }
  });

  // Review page: an "Edit" button enables the inputs of its file. Inputs of
  // ready files start disabled, so the browser does not send them.
  document.addEventListener("click", function (evt) {
    var btn = evt.target.closest && evt.target.closest("[data-edit]");
    if (!btn) return;
    var row = btn.closest("[data-row]");
    if (!row) return;
    row.querySelectorAll("input, select").forEach(function (el) { el.disabled = false; });
    btn.hidden = true;
    var first = row.querySelector("input:not([type=checkbox]), select");
    if (first) first.focus();
  });

  // While an htmx request of a button or a form runs, that element is marked busy
  // (the CSS dims busy buttons). Regions that poll, like #status, are not marked.
  function busyTarget(evt) {
    var el = evt.detail.elt;
    if (!el || !el.tagName) return null;
    return el.tagName === "BUTTON" || el.tagName === "FORM" ? el : null;
  }
  document.addEventListener("htmx:beforeRequest", function (evt) {
    var el = busyTarget(evt);
    if (el) el.setAttribute("aria-busy", "true");
  });
  document.addEventListener("htmx:afterRequest", function (evt) {
    var el = busyTarget(evt);
    if (el) el.removeAttribute("aria-busy");
  });

  // trapFocus keeps Tab and Shift+Tab inside root (phone menu, confirm dialog).
  // Use it as @keydown.tab="trapFocus($event, $el)".
  window.trapFocus = function (evt, root) {
    var items = Array.prototype.filter.call(
      root.querySelectorAll("a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex='-1'])"),
      function (el) { return el.getClientRects().length > 0; }
    );
    if (!items.length) return;
    var first = items[0], last = items[items.length - 1], active = document.activeElement;
    if (evt.shiftKey && (active === first || !root.contains(active))) {
      evt.preventDefault();
      last.focus();
    } else if (!evt.shiftKey && (active === last || !root.contains(active))) {
      evt.preventDefault();
      first.focus();
    }
  };

  // isPolling <elt> : true for an element that polls (its hx-trigger has "every").
  // Failed polls show the offline banner, never a toast (spec 4.3).
  function isPolling(elt) {
    return !!(elt && elt.getAttribute && /\bevery\b/.test(elt.getAttribute("hx-trigger") || ""));
  }

  // setOffline <on> : shows or hides the "not reachable" banner.
  function setOffline(on) {
    var b = document.getElementById("offline-banner");
    if (b) b.hidden = !on;
    if (on) document.body.setAttribute("data-offline", "");
    else document.body.removeAttribute("data-offline");
  }

  // Network failures.
  document.addEventListener("htmx:sendError", function (evt) {
    if (isPolling(evt.detail.elt)) setOffline(true);
    else toast("The device is not reachable. Check the connection and try again.", "error");
  });

  // Any answer from the server means the device is back.
  document.addEventListener("htmx:afterRequest", function (evt) {
    var xhr = evt.detail.xhr;
    if (xhr && xhr.status > 0) setOffline(false);
  });

  // Error responses: actions send their own toast via HX-Trigger; otherwise fall back.
  document.addEventListener("htmx:responseError", function (evt) {
    var xhr = evt.detail.xhr;
    if (isPolling(evt.detail.elt)) return;
    if (xhr && (xhr.getResponseHeader("HX-Trigger") || xhr.getResponseHeader("HX-Force-Dialog"))) return;
    toast("That did not work. Try again.", "error");
  });

  // Polling pauses while the page is hidden; when it is shown again, the
  // polling regions refresh once at once ("page-visible from:body").
  document.addEventListener("visibilitychange", function () {
    if (!document.hidden) document.body.dispatchEvent(new CustomEvent("page-visible"));
  });
})();

// Alpine components.

// uploader: per-file XHR upload with progress; redirects to the review page.
// Each file can be cancelled, or all at once (spec 11.4).
window.uploader = function () {
  // xhrs holds the running request per item key. It is kept out of the
  // reactive data: a proxied XMLHttpRequest cannot be called.
  var xhrs = {};
  return {
    items: [],
    ids: [],
    over: false,
    busy: false,
    finished: false,
    seq: 0,
    get hasError() {
      return this.items.some(function (i) { return i.state === "error"; });
    },
    // countText: "3 of 12 files uploaded" while a batch runs (spec 8);
    // cancelled files do not count.
    get countText() {
      var n = this.items.filter(function (i) { return i.state === "done" || i.state === "error"; }).length;
      var total = this.items.filter(function (i) { return i.state !== "cancelled"; }).length;
      return n + " of " + total + " files uploaded";
    },
    // guard asks before the page is left while an upload runs; it is set
    // only while busy.
    guard: function (e) {
      e.preventDefault();
      e.returnValue = "";
    },
    label: function (it) {
      if (it.state === "uploading" && it.pct >= 100) return "Processing …";
      if (it.state === "uploading") return it.pct + " %";
      if (it.state === "cancelled") return "Cancelled";
      return it.state === "error" ? "Error" : it.state === "done" ? "Done" : "Waiting";
    },
    // cancel stops one file: a waiting file is skipped, a running upload is
    // aborted. Once the file is sent ("Processing …") the button is hidden.
    cancel: function (it) {
      if (it.state === "waiting") it.state = "cancelled";
      else if (it.state === "uploading" && it.pct < 100 && xhrs[it.key]) xhrs[it.key].abort();
    },
    cancelAll: function () {
      var self = this;
      this.items.forEach(function (it) { self.cancel(it); });
    },
    drop: function (e) {
      this.over = false;
      this.pick(e.dataTransfer.files);
    },
    pick: function (files) {
      for (var i = 0; i < files.length; i++) {
        this.items.push({ key: ++this.seq, file: files[i], name: files[i].name, pct: 0, state: "waiting", err: "" });
      }
      this.finished = false;
      this.run();
    },
    run: async function () {
      if (this.busy) return;
      this.busy = true;
      window.addEventListener("beforeunload", this.guard);
      for (var i = 0; i < this.items.length; i++) {
        if (this.items[i].state === "waiting") await this.send(this.items[i]);
      }
      window.removeEventListener("beforeunload", this.guard);
      this.busy = false;
      this.finished = true;
      if (this.ids.length && !this.hasError) this.review();
    },
    review: function () {
      location.href = "/upload/" + this.ids.join(",");
    },
    send: function (it) {
      var self = this;
      return new Promise(function (resolve) {
        var xhr = new XMLHttpRequest();
        xhrs[it.key] = xhr;
        var fd = new FormData();
        fd.append("file", it.file, it.name);
        it.state = "uploading";
        xhr.open("POST", "/upload");
        xhr.setRequestHeader("Accept", "application/json");
        xhr.upload.onprogress = function (e) {
          if (e.lengthComputable) it.pct = Math.min(100, Math.round((e.loaded / e.total) * 100));
        };
        xhr.onloadend = function () { delete xhrs[it.key]; };
        function fail(msg) {
          it.state = "error";
          it.err = msg;
          resolve();
        }
        xhr.onerror = function () { fail("The device is not reachable."); };
        xhr.onabort = function () {
          it.state = "cancelled";
          it.pct = 0;
          resolve();
        };
        xhr.onload = function () {
          var body = {};
          try { body = JSON.parse(xhr.responseText); } catch (e) { /* not JSON */ }
          if (xhr.status === 200 && body.uploads) {
            body.uploads.forEach(function (u) { self.ids.push(u.id); });
            it.pct = 100;
            it.state = "done";
            resolve();
          } else {
            fail(body.error || "Upload failed. Try again.");
          }
        };
        xhr.send(fd);
      });
    },
  };
};

// reviewCounts counts the rows of the upload review page (root is its form),
// with the rule of spec 12.1: a skipped row is
// skipped; a row with a system to choose, an open conflict, no system or a
// script needs a decision; every other row is ready. data-skipped on the form counts the
// discarded files.
window.reviewCounts = function (root) {
  var ready = 0, decide = 0, skipped = Number(root.dataset.skipped || 0);
  root.querySelectorAll("[data-review-row]").forEach(function (row) {
    var skip = row.querySelector('input[name^="skip|"]');
    if (skip && skip.checked) { skipped++; return; }
    var sel = row.querySelector('select[name^="system|"]');
    var rep = row.querySelector(".replace-one");
    var open = (sel && sel.required && !sel.value) || (rep && !rep.checked) || row.hasAttribute("data-nosys") || row.hasAttribute("data-script");
    if (open) decide++; else ready++;
  });
  return { ready: ready, decide: decide, skipped: skipped };
};

// reviewLine is the count line for screen readers, from reviewCounts.
window.reviewLine = function (root) {
  var c = window.reviewCounts(root), ready = c.ready, decide = c.decide, skipped = c.skipped;
  function files(n) { return n + (n === 1 ? " file" : " files"); }
  return files(ready) + " ready, " + files(decide) + (decide === 1 ? " needs a decision" : " need a decision") + ", " + files(skipped) + " skipped";
};

// waitRestart: after a restart of the device, wait until the web UI is down
// and up again, then reload. /healthz is for the loopback only, so a static file is
// used. After 30 s the page reloads anyway, in case the restart was missed.
window.waitRestart = function () {
  var down = false, started = Date.now();
  (function poll() {
    fetch("/static/app.js", { cache: "no-store" })
      .then(function (r) { if (!r.ok) throw new Error("down"); })
      .then(function () {
        if (down || Date.now() - started > 30000) location.reload();
        else setTimeout(poll, 2000);
      })
      .catch(function () { down = true; setTimeout(poll, 2000); });
  })();
};

// jobView: live job progress through Server-Sent Events. A job without steps
// (apt) shows the time since it was queued instead of a percent.
window.jobView = function (ds) {
  var labels = { queued: "Queued", running: "Running …", done: "Done", failed: "Failed", aborted: "Stopped" };
  return {
    status: ds.status,
    progress: parseFloat(ds.progress) || 0,
    link: ds.link || "",
    log: ds.log ? ds.log.split("\n") : [],
    steps: ds.steps !== "false",
    created: parseInt(ds.created, 10) || 0,
    now: Date.now(),
    timer: null,
    get statusText() { return labels[this.status] || this.status; },
    get finished() { return this.status === "done" || this.status === "failed" || this.status === "aborted"; },
    get bigText() {
      if (this.steps) return Math.round(this.progress * 100) + " %";
      if (this.finished || !this.created) return this.statusText;
      var s = Math.max(0, Math.floor(this.now / 1000 - this.created));
      return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
    },
    init: function () {
      var self = this;
      if (this.finished) return;
      if (!this.steps) {
        this.timer = setInterval(function () { self.now = Date.now(); }, 1000);
      }
      var es = new EventSource("/jobs/" + ds.id + "/events");
      es.onmessage = function (e) {
        var j = JSON.parse(e.data);
        self.status = j.status;
        self.progress = j.progress || 0;
        self.link = j.link || "";
        self.log = j.log || [];
        self.$nextTick(function () {
          if (self.$refs.log) self.$refs.log.scrollTop = self.$refs.log.scrollHeight;
        });
        if (self.finished) self.stop(es);
      };
      es.onerror = function () {
        if (self.finished) self.stop(es);
      };
    },
    stop: function (es) {
      es.close();
      if (this.timer) clearInterval(this.timer);
      this.timer = null;
    },
  };
};

// gamesBulk: the ticked rows of the games list and the bulk bar (spec 7.2).
// While rows are ticked, body.selecting hides the changes banner on phones
// (one bottom bar at a time).
window.gamesBulk = function () {
  return {
    sel: [],
    init: function () {
      this.$watch("sel", function (v) { document.body.classList.toggle("selecting", v.length > 0); });
    },
    destroy: function () { document.body.classList.remove("selecting"); },
    // all ticks every row that is shown, or clears the ticks when all are ticked.
    all: function () {
      var vals = Array.prototype.map.call(this.$root.querySelectorAll("input.check"), function (i) { return i.value; });
      this.sel = this.sel.length === vals.length ? [] : vals;
    },
  };
};

// "/" puts the focus in the search field, unless the focus is in a text field.
document.addEventListener("keydown", function (e) {
  if (e.key !== "/" || e.ctrlKey || e.metaKey || e.altKey) return;
  var t = e.target;
  if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
  var q = document.getElementById("q");
  if (!q) return;
  e.preventDefault();
  q.focus();
});

// btLive: live Bluetooth device list while a scan runs (Server-Sent Events).
window.btLive = function () {
  return {
    scanning: false,
    source: null,
    listen: function () {
      var self = this;
      if (this.source) this.source.close();
      this.scanning = true;
      var es = new EventSource("/bluetooth/events");
      this.source = es;
      es.onmessage = function (e) {
        var el = self.$refs.list;
        if (!el) return;
        el.innerHTML = e.data;
        if (window.htmx) htmx.process(el);
      };
      es.onerror = function () {
        // The server closes the stream when the scan ends; do not reconnect.
        es.close();
        self.source = null;
        self.scanning = false;
        document.body.dispatchEvent(new CustomEvent("bt-updated"));
      };
    },
  };
};

// tabs <names> : Alpine component of a tab bar (ARIA tabs pattern). The first
// name is the default; the active tab is kept in the URL hash, so a reload or
// a link like /system#logs opens it. Left/Right/Home/End move and activate.
window.tabs = function (names) {
  return {
    tab: names[0],
    init: function () {
      this.fromHash();
      var self = this;
      window.addEventListener("hashchange", function () { self.fromHash(); });
    },
    fromHash: function () {
      var h = location.hash.slice(1);
      if (names.indexOf(h) >= 0) this.tab = h;
    },
    pick: function (name, focus) {
      this.tab = name;
      history.replaceState(null, "", "#" + name);
      if (focus) this.$nextTick(function () { var el = document.getElementById("tab-" + name); if (el) el.focus(); });
    },
    key: function (e) {
      var i = names.indexOf(this.tab), n = names.length, j = -1;
      if (e.key === "ArrowRight") j = (i + 1) % n;
      else if (e.key === "ArrowLeft") j = (i - 1 + n) % n;
      else if (e.key === "Home") j = 0;
      else if (e.key === "End") j = n - 1;
      if (j < 0) return;
      e.preventDefault();
      this.pick(names[j], true);
    }
  };
};

// rowMenu: the "..." menu of a game row (open state, arrow keys, rename mode).
window.rowMenu = function () {
  return {
    edit: false,
    menu: false,
    items() { return [].slice.call(this.$refs.menu.querySelectorAll("[role=menuitem]")); },
    toggle() {
      this.menu = !this.menu;
      if (this.menu) this.$nextTick(() => this.items()[0].focus());
    },
    close() { this.menu = false; this.$refs.btn.focus(); },
    go(d) {
      var it = this.items();
      it[(it.indexOf(document.activeElement) + d + it.length) % it.length].focus();
    },
    rename() {
      this.menu = false;
      this.edit = true;
      this.$nextTick(() => this.$root.querySelector("input[name=name]").focus());
    },
  };
};

// After a confirmed delete the row loses its menu. When the changes banner has
// refreshed, focus its Apply button (or the search box) so focus is not lost.
(function () {
  var pending = false;
  window.focusAfterDelete = function () { pending = true; };
  document.addEventListener("htmx:afterSettle", function (e) {
    var elt = (e.detail && e.detail.elt) || e.target;
    if (!pending || !elt || elt.id !== "changes-banner") return;
    pending = false;
    var el = document.getElementById("apply-changes") || document.getElementById("q");
    if (el) el.focus();
  });
})();
