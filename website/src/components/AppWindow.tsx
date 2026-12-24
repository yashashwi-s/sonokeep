export type AppView = "gallery" | "songs" | "tags" | "classical" | "electronic";

const VIEWS: Record<AppView, { width: number; height: number; alt: string }> = {
  gallery: { width: 2000, height: 1248, alt: "SonoKeep on a Mac: a wall of album covers, with the playing song and what comes next on the right" },
  songs: { width: 1840, height: 1115, alt: "SonoKeep on a Mac: the column browser above a list of songs with format, sample rate and star ratings" },
  tags: { width: 2880, height: 1800, alt: "SonoKeep on a Mac: a list of songs with the panel for editing titles, credits and covers" },
  classical: { width: 2880, height: 1800, alt: "SonoKeep on a Mac: the Classical view with composer, work and its movements" },
  electronic: { width: 1840, height: 1115, alt: "SonoKeep on a Mac: the ten-band equalizer with headphone profiles" },
};

// A picture of version 1.0 on the Mac, from public/assets and public/screens.
export function AppWindow({ view, sizes, eager = false }: { view: AppView; sizes: string; eager?: boolean }) {
  const { width, height, alt } = VIEWS[view];
  const [src, srcSet] = view === "gallery"
    ? ["/assets/screenshot-dark-1000.webp", "/previews/mac-dark.webp 640w, /assets/screenshot-dark-1000.webp 1000w, /assets/screenshot-dark.webp 2000w"]
    : [`/previews/${view}.webp`, `/previews/${view}.webp 960w, /screens/${view}.webp ${width}w`];
  return (
    <img className="app-window" src={src} srcSet={srcSet} sizes={sizes} width={width} height={height} alt={alt}
      loading={eager ? undefined : "lazy"} decoding="async" fetchPriority={eager ? "high" : undefined} />
  );
}
