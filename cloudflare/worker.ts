// Entrada do Worker na Cloudflare.
// - fetch: o handler gerado pelo OpenNext (o app Next.js inteiro).
// - scheduled: substitui o cron da Vercel (vercel.json → /api/cron/limpeza).
//   Igual à Vercel, manda "Authorization: Bearer $CRON_SECRET". Sem o secret
//   CRON_SECRET configurado, não chama nada (na Vercel a rota respondia 503).

// @ts-ignore: gerado no build (`opennextjs-cloudflare build`)
import { default as handler } from "../.open-next/worker.js";

type Env = { CRON_SECRET?: string } & Record<string, unknown>;

export default {
	fetch: handler.fetch,

	async scheduled(_event: unknown, env: Env, ctx: { waitUntil(p: Promise<unknown>): void }) {
		if (!env.CRON_SECRET) {
			console.log("[cron] CRON_SECRET não configurada; limpeza ignorada (o pg_cron do Supabase é a rotina principal).");
			return;
		}
		const req = new Request("https://meli.internal/api/cron/limpeza", {
			headers: { authorization: `Bearer ${env.CRON_SECRET}` },
		});
		const res: Response = await handler.fetch(req, env, ctx);
		console.log("[cron] /api/cron/limpeza →", res.status, await res.text());
	},
};
