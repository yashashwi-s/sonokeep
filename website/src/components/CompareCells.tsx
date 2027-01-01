import type { CompareRow, PlayerId } from "@/data/compare";

// An empty value means nothing was found on the maker's own pages. The dash is drawn in
// CSS; screen readers hear the words.
export function CompareCell({ value }: { value: string }) {
  if (!value) return <span className="unknown"><span className="sr-only">Nothing found on the maker’s pages</span></span>;
  return <>{value}</>;
}

export function OwnCell({ value }: { value: string }) {
  const [, yes, rest] = /^(Yes[.,])\s*(.*)$/.exec(value) ?? [];
  if (!yes) return <>{value}</>;
  return (
    <>
      <span className="yes">
        <svg aria-hidden="true" viewBox="0 0 16 16" width="16" height="16" fill="none"><path d="m2.5 8.6 3.6 3.6 7.4-8" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
        {yes}
      </span>{" "}{rest}
    </>
  );
}

export function DuelRows({ rows, rival }: { rows: readonly CompareRow[]; rival: PlayerId }) {
  return (
    <tbody>
      {rows.map(row => (
        <tr key={row.id}>
          <th scope="row">
            <details className="explain">
              <summary>{row.question}<span aria-hidden="true">?</span></summary>
              <p>{row.explanation}</p>
            </details>
          </th>
          <td><OwnCell value={row.values.sonokeep} /></td>
          <td><CompareCell value={row.values[rival]} /></td>
        </tr>
      ))}
    </tbody>
  );
}

export const TABLE_NOTE = "Select a question for the details. A dash means we found nothing about it on the maker’s pages.";
