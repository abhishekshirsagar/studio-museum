import { Server, routePartykitRequest } from "partyserver";
import { jwtVerify, createRemoteJWKSet } from "jose";

type Env = {
  Rooms: DurableObjectNamespace;
  SUPABASE_PROJECT_REF: string;
};

type ClientMsg = {
  t: "state";
  u: number;
  yaw: number;
  name: string;
  sid: string;
  uploadingFrameId: number | null;
};

type ServerMsg =
  | {
      t: "state";
      from: string;
      u: number;
      yaw: number;
      name: string;
      sid: string;
      uploadingFrameId: number | null;
    }
  | { t: "leave"; from: string; sid: string };

let JWKS: ReturnType<typeof createRemoteJWKSet> | null = null;
function getJwks(projectRef: string) {
  if (JWKS) return JWKS;
  JWKS = createRemoteJWKSet(
    new URL(`https://${projectRef}.supabase.co/auth/v1/.well-known/jwks.json`),
  );
  return JWKS;
}

export class PresenceRoom extends Server<Env> {
  static options = { hibernate: true };

  static async onBeforeConnect(
    request: Request,
    { env }: { env: Env },
  ): Promise<Request | Response> {
    const url = new URL(request.url);
    const token = url.searchParams.get("token");
    if (!token) return new Response("no token", { status: 401 });
    try {
      const { payload } = await jwtVerify(
        token,
        getJwks(env.SUPABASE_PROJECT_REF),
        {
          issuer: `https://${env.SUPABASE_PROJECT_REF}.supabase.co/auth/v1`,
          audience: "authenticated",
        },
      );
      const req = new Request(request);
      req.headers.set("X-User-Id", String(payload.sub ?? ""));
      return req;
    } catch {
      return new Response("invalid token", { status: 401 });
    }
  }

  #latest = new Map<string, ClientMsg>();

  onConnect(conn: any) {
    for (const [fromId, st] of this.#latest) {
      if (fromId === conn.id) continue;
      const snapshot: ServerMsg = {
        t: "state",
        from: fromId,
        u: st.u,
        yaw: st.yaw,
        name: st.name,
        sid: st.sid,
        uploadingFrameId: st.uploadingFrameId,
      };
      conn.send(JSON.stringify(snapshot));
    }
  }

  onMessage(conn: any, raw: string | ArrayBuffer) {
    if (typeof raw !== "string") return;
    let msg: ClientMsg;
    try {
      msg = JSON.parse(raw);
    } catch {
      return;
    }
    if (!msg || msg.t !== "state") return;
    if (typeof msg.u !== "number" || !Number.isFinite(msg.u)) return;
    if (typeof msg.yaw !== "number" || !Number.isFinite(msg.yaw)) return;
    if (typeof msg.name !== "string" || msg.name.length > 40) return;
    if (typeof msg.sid !== "string" || msg.sid.length === 0 || msg.sid.length > 64) return;
    if (
      msg.uploadingFrameId !== null &&
      !(
        Number.isInteger(msg.uploadingFrameId) &&
        msg.uploadingFrameId >= 0 &&
        msg.uploadingFrameId < 250
      )
    ) {
      return;
    }

    this.#latest.set(conn.id, msg);
    const out: ServerMsg = {
      t: "state",
      from: conn.id,
      u: msg.u,
      yaw: msg.yaw,
      name: msg.name,
      sid: msg.sid,
      uploadingFrameId: msg.uploadingFrameId,
    };
    this.broadcast(JSON.stringify(out), [conn.id]);
  }

  onClose(conn: any) {
    const last = this.#latest.get(conn.id);
    this.#latest.delete(conn.id);
    const out: ServerMsg = { t: "leave", from: conn.id, sid: last?.sid ?? "" };
    this.broadcast(JSON.stringify(out));
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return (
      (await routePartykitRequest(request, env as any)) ??
      new Response("not found", { status: 404 })
    );
  },
};
