import { bindings, defineConfig } from "cf/config";
import * as entrypoint from "./src/index.ts" with { type: "cf-worker" };

export default defineConfig({
  worker: {
    name: "xscomic-site",
    entrypoint,
    compatibilityDate: "2026-11-27",
    domains: ["xscomic.net", "www.xscomic.net"],
    observability: {
      enabled: true,
      traces: {
        enabled: true,
      },
    },
    env: {
      RELEASES: bindings.r2({ name: "xscomic-releases" }),
    },
  },
});
