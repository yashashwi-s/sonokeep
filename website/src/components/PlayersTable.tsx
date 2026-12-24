import { COMPARE_PLAYERS, COMPARE_ROWS, type PlayerId, type RowId } from "@/data/compare";
import { CompareCell, OwnCell } from "./CompareCells";

// A few players and rows of the big comparison, for the guides. Same data, so
// the guides can't say something else than /compare.
export function PlayersTable({ label, players, rows }: { label: string; players: PlayerId[]; rows: RowId[] }) {
  return (
    <div className="table-scroll" tabIndex={0} role="region" aria-label={`${label}, scrolls horizontally`}>
      <table className="data-table compare-table">
        <caption>{label}</caption>
        <thead><tr>
          <th scope="col">Your question</th>
          <th scope="col" className="col-sonokeep">SonoKeep</th>
          {players.map(id => <th scope="col" key={id}>{COMPARE_PLAYERS.find(p => p.id === id)!.name}</th>)}
        </tr></thead>
        <tbody>
          {rows.map(id => {
            const row = COMPARE_ROWS.find(item => item.id === id)!;
            return (
              <tr key={id}>
                <th scope="row">{row.question}</th>
                <td className="col-sonokeep"><OwnCell value={row.values.sonokeep} /></td>
                {players.map(player => <td key={player}><CompareCell value={row.values[player]} /></td>)}
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}
