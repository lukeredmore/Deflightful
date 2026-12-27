import { serviceClient } from "../_shared/auth.ts";
import { withCors } from "../_shared/cors.ts";
import { handler } from "./handler.ts";

const db = serviceClient();
Deno.serve(
  withCors((req) => handler(req, { db, env: (n) => Deno.env.get(n) })),
);
