import { assertEquals } from "jsr:@std/assert@1";
import { insertPrivateFlight, makeUser, test, testDb } from "./test_util.ts";
import { canSee, isPrivateFlight } from "./visible_flight.ts";

const db = await testDb();

Deno.test("everyone sees an airline flight, only the owner sees a private one", () => {
  assertEquals(canSee({ owner_id: null }, "a"), true);
  assertEquals(canSee({}, "a"), true);
  assertEquals(canSee({ owner_id: null }, null), true);
  assertEquals(canSee({ owner_id: "a" }, "a"), true);
  assertEquals(canSee({ owner_id: "a" }, "b"), false);
  assertEquals(canSee({ owner_id: "a" }, null), false);
});

Deno.test("a flight is private when it has an owner", () => {
  assertEquals(isPrivateFlight({ owner_id: "a" }), true);
  assertEquals(isPrivateFlight({ owner_id: null }), false);
  assertEquals(isPrivateFlight({}), false);
});

test(db, "insertPrivateFlight makes an owned, followed flight", async () => {
  const a = await makeUser(db);
  const { id } = await insertPrivateFlight(db, a, { status: "en_route" });
  const f = await db.from("flights").select("owner_id, provider_id, status")
    .eq("id", id).single();
  assertEquals(f.data, {
    owner_id: a,
    provider_id: `private:${id}`,
    status: "en_route",
  });
  const uf = await db.from("user_flights").select("user_id").eq(
    "flight_id",
    id,
  );
  assertEquals(uf.data, [{ user_id: a }]);
});
