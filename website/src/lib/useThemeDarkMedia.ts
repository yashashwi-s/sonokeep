"use client";

import { useEffect, useState } from "react";

const STORAGE_KEY = "sonokeep-theme";

function readDarkMedia(): string {
  if (typeof document === "undefined") return "(prefers-color-scheme: dark)";
  const attr = document.documentElement.getAttribute("data-theme");
  if (attr === "dark") return "all";
  if (attr === "light") return "not all";
  return "(prefers-color-scheme: dark)";
}

export function useThemeDarkMedia(): string {
  const [darkMedia, setDarkMedia] = useState<string>(
    "(prefers-color-scheme: dark)"
  );

  useEffect(() => {
    const sync = () => setDarkMedia(readDarkMedia());
    sync();

    const observer = new MutationObserver(sync);
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["data-theme"],
    });

    const onStorage = (e: StorageEvent) => {
      if (e.key !== STORAGE_KEY) return;
      if (e.newValue === "dark" || e.newValue === "light") {
        document.documentElement.setAttribute("data-theme", e.newValue);
      } else {
        document.documentElement.removeAttribute("data-theme");
      }
      sync();
    };
    window.addEventListener("storage", onStorage);

    return () => {
      observer.disconnect();
      window.removeEventListener("storage", onStorage);
    };
  }, []);

  return darkMedia;
}
