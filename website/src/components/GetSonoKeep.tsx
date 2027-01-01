import { APP_STORE_URL } from "@/lib/seo";
import { AVAILABILITY } from "@/data/launch";

// The way to the App Store, with what a visitor needs to know before tapping it.
export function GetSonoKeep({ note = AVAILABILITY }: { note?: string }) {
  return (
    <div className="get-sonokeep">
      <a className="btn" href={APP_STORE_URL}>Download on the Mac App Store</a>
      <p>{note}</p>
    </div>
  );
}
