import type { Metadata } from "next";
import Link from "@/components/IntentLink";
import { Shell } from "@/components/Shell";
import { SiteFooter } from "@/components/SiteFooter";
import { SiteHeader } from "@/components/SiteHeader";

export const metadata: Metadata = {
  title: "Page Not Found | SonoKeep",
  description: "The requested SonoKeep page could not be found.",
};

export default function NotFoundPage() {
  return (
    <Shell header={<SiteHeader />} footer={<SiteFooter />}>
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
    </Shell>
  );
}
