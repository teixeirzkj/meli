import { defineCloudflareConfig } from "@opennextjs/cloudflare";
import staticAssetsIncrementalCache from "@opennextjs/cloudflare/overrides/incremental-cache/static-assets-incremental-cache";

// Todas as páginas do app são dinâmicas (sessão do Supabase via cookie).
// As poucas páginas pré-renderizadas saem dos static assets (somente leitura),
// sem precisar de R2.
export default defineCloudflareConfig({
	incrementalCache: staticAssetsIncrementalCache,
	enableCacheInterception: true,
});
