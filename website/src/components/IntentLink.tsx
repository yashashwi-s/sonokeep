"use client";

import NextLink from "next/link";
import { useRouter } from "next/navigation";
import { useRef, type ComponentProps, type FocusEvent, type PointerEvent, type TouchEvent } from "react";

type Props = ComponentProps<typeof NextLink>;

// Next prefetches every link as it scrolls into view. On long pages that means
// a dozen route payloads fetched and parsed on the main thread mid-scroll,
// which shows up as dropped frames. Prefetch on intent instead: a short hover
// dwell (a cursor sweeping past during a scroll never qualifies), a touch or
// keyboard focus. That still starts the fetch well before the click lands.
const DWELL_MS = 90;

export default function Link({ href, prefetch, onPointerEnter, onPointerLeave, onTouchStart, onFocus, ...rest }: Props) {
  const router = useRouter();
  const timer = useRef<number | undefined>(undefined);
  const target = typeof href === "string" && href.startsWith("/") && !href.startsWith("//") ? href : null;
  const enabled = prefetch !== false && target !== null;

  const warm = () => {
    window.clearTimeout(timer.current);
    if (enabled) router.prefetch(target);
  };

  return (
    <NextLink
      {...rest}
      href={href}
      prefetch={false}
      onPointerEnter={(e: PointerEvent<HTMLAnchorElement>) => {
        onPointerEnter?.(e);
        if (enabled && e.pointerType === "mouse") timer.current = window.setTimeout(warm, DWELL_MS);
      }}
      onPointerLeave={(e: PointerEvent<HTMLAnchorElement>) => {
        onPointerLeave?.(e);
        window.clearTimeout(timer.current);
      }}
      onTouchStart={(e: TouchEvent<HTMLAnchorElement>) => {
        onTouchStart?.(e);
        warm();
      }}
      onFocus={(e: FocusEvent<HTMLAnchorElement>) => {
        onFocus?.(e);
        warm();
      }}
    />
  );
}
