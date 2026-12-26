import { serviceClient } from "../_shared/auth.ts";
import { lazyAeroApi } from "../_shared/limits.ts";
import { selectProviders } from "../_shared/providers/select.ts";
import { handler } from "./handler.ts";

const db = serviceClient();
const providers = selectProviders(db);
const aero = providers.names.status === "aeroapi" ? lazyAeroApi(db) : null;
Deno.serve((req) => handler(req, { db, status: providers.status, aero }));
