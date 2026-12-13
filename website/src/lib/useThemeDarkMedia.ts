"use client";

import { useSyncExternalStore } from "react";

function readDarkMedia() {
  return document.documentElement.dataset.theme === "light" ? "not all" : "all";
}

function subscribe(sync: () => void) {
  const root = document.documentElement;
  const observer = new MutationObserver(sync);
  observer.observe(root, { attributes: true, attributeFilter: ["data-theme"] });

  function onStorage(event: StorageEvent) {
    if (event.key === "sonokeep-theme") {
      root.dataset.theme = event.newValue === "light" ? "light" : "dark";
    }
  }
  window.addEventListener("storage", onStorage);
  return () => {
    observer.disconnect();
    window.removeEventListener("storage", onStorage);
  };
}

// Match the dark default during hydration, but read the current theme immediately
// when a client-only viewer opens after a theme change.
export function useThemeDarkMedia() {
  return useSyncExternalStore(subscribe, readDarkMedia, () => "all");
}
