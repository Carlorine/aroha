// Runs wishes.js on Cloudflare, with one Durable Object that keeps all messages. Nothing here may log.
import { DurableObject } from "cloudflare:workers";
import { answer, Box } from "./wishes.js";

export default {
  fetch(request, env) {
    return answer(request, {
      // Cloudflare counts by address for a minute. We keep no address.
      allow: async () => (await env.SENDERS.limit({ key: request.headers.get("CF-Connecting-IP") ?? "" })).success,
      box: env.BOX.get(env.BOX.idFromName("box")),
      token: env.READ_TOKEN,
    });
  },
};

export class WishBox extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.box = new Box(ctx.storage.kv);
  }

  add(wish) {
    return this.box.add(wish);
  }

  list() {
    return this.box.list();
  }

  remove(id) {
    return this.box.remove(id);
  }
}
