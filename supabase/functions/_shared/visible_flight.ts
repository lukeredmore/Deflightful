// Who may see a flights row. A private flight has an owner and is visible to them alone; an airline flight
// has none (migration 20261225000001). Edge Functions read with the service role, which skips RLS, so each
// one that reads a flight for a caller checks here first and answers not_found, as for an unknown id.

interface Owned {
  /** Read the column: a row without it counts as an airline flight. */
  owner_id?: string | null;
}

export function isPrivateFlight(flight: Owned): boolean {
  return !!flight.owner_id;
}

/** Whether `userId` (null: nobody signed in) may see `flight`. */
export function canSee(flight: Owned, userId: string | null): boolean {
  return !isPrivateFlight(flight) || flight.owner_id === userId;
}
