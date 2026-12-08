import type { FaqEntry } from "@/lib/seo";

interface FaqAccordionProps {
  items: FaqEntry[];
  openFirst?: boolean;
}

export function FaqAccordion({ items, openFirst = false }: FaqAccordionProps) {
  return (
    <div className="faq-list">
      {items.map((item, idx) => (
        <details
          key={item.question}
          className="faq-item"
          open={openFirst && idx === 0}
        >
          <summary>{item.question}</summary>
          <div className="faq-body">{item.answer}</div>
        </details>
      ))}
    </div>
  );
}
