import Link from "next/link";
import { buildPageMetadata } from "@/lib/seo";

export const metadata = buildPageMetadata({
  title: "Page Not Found | SonoKeep",
  description: "The requested SonoKeep page could not be found.",
  path: "/404",
  indexable: false,
});

export default function NotFoundPage() {
  return (
    <section className="page-head" aria-labelledby="not-found-h1">
      <div className="wrap">
        <h1 id="not-found-h1">Page not found.</h1>
        <p className="lead">
          The page you requested is not at this address. Use the links below to
          browse SonoKeep.
        </p>
        <div className="cta-row">
          <Link className="btn btn-primary" href="/">
            Back to Home
          </Link>
          <Link className="text-link" href="/features">
            Explore Features
          </Link>
          <Link className="text-link" href="/support">
            Support
          </Link>
        </div>
      </div>
    </section>
  );
}
