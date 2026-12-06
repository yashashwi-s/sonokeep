(function () {
  "use strict";

  var KEY = "sonokeep-theme";
  var root = document.documentElement;
  var darkQ = window.matchMedia ? window.matchMedia("(prefers-color-scheme: dark)") : null;
  var reduced = window.matchMedia ? window.matchMedia("(prefers-reduced-motion: reduce)") : null;

  function activeTheme() {
    var attr = root.getAttribute("data-theme");
    return attr === "dark" || attr === "light" ? attr : (darkQ && darkQ.matches ? "dark" : "light");
  }

  function setShot(el, active) {
    if (!el) return;
    if (active) {
      el.removeAttribute("loading");
      el.setAttribute("fetchpriority", "high");
    } else {
      el.setAttribute("loading", "lazy");
      el.removeAttribute("fetchpriority");
    }
  }

  function syncThemeUI() {
    var isDark = activeTheme() === "dark";
    var explicit = root.getAttribute("data-theme");
    var toggles = document.querySelectorAll("[data-theme-toggle]");
    for (var i = 0; i < toggles.length; i += 1) {
      toggles[i].setAttribute("aria-pressed", isDark ? "true" : "false");
    }
    var metas = document.querySelectorAll('meta[name="theme-color"]');
    for (var m = 0; m < metas.length; m += 1) {
      var darkMeta = explicit ? isDark : (metas[m].getAttribute("media") || "").indexOf("dark") !== -1;
      metas[m].setAttribute("content", darkMeta ? "#111214" : "#ffffff");
    }
    setShot(document.querySelector(".shot-dark"), isDark);
    setShot(document.querySelector(".shot-light"), !isDark);
  }

  function toggleTheme() {
    var next = activeTheme() === "dark" ? "light" : "dark";
    root.setAttribute("data-theme", next);
    try { localStorage.setItem(KEY, next); } catch (e) {}
    syncThemeUI();
  }

  function initMenu() {
    var btn = document.getElementById("mobile-menu-toggle");
    var drawer = document.getElementById("mobile-drawer");
    if (!btn || !drawer) return;
    btn.addEventListener("click", function () {
      btn.setAttribute("aria-expanded", drawer.classList.toggle("is-open") ? "true" : "false");
    });
    drawer.addEventListener("click", function (e) {
      if (e.target && e.target.tagName === "A") {
        drawer.classList.remove("is-open");
        btn.setAttribute("aria-expanded", "false");
      }
    });
  }

  function initReveal() {
    var nodes = document.querySelectorAll(".reveal");
    if (!nodes.length || (reduced && reduced.matches) || !("IntersectionObserver" in window)) return;
    window.addEventListener("scroll", function () {
      root.classList.add("js-reveal");
      var io = new IntersectionObserver(function (entries) {
        for (var j = 0; j < entries.length; j += 1) {
          if (entries[j].isIntersecting) {
            entries[j].target.classList.remove("is-below");
            entries[j].target.classList.add("is-visible");
            io.unobserve(entries[j].target);
          }
        }
      }, { rootMargin: "0px 0px -24px 0px", threshold: 0.01 });
      for (var k = 0; k < nodes.length; k += 1) {
        if (nodes[k].getBoundingClientRect().top > window.innerHeight) {
          nodes[k].classList.add("is-below");
          io.observe(nodes[k]);
        }
      }
    }, { once: true, passive: true });
  }

  document.addEventListener("DOMContentLoaded", function () {
    var toggles = document.querySelectorAll("[data-theme-toggle]");
    for (var i = 0; i < toggles.length; i += 1) toggles[i].addEventListener("click", toggleTheme);
    if (darkQ && typeof darkQ.addEventListener === "function") darkQ.addEventListener("change", syncThemeUI);
    syncThemeUI();
    initMenu();
    initReveal();
  });
})();
