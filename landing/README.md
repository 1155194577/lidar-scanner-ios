# LiDAR Scanner landing page

Static HTML/CSS/JavaScript served by Cloudflare Workers Static Assets at https://lidar.johnny-co.tech. The hero point-cloud explorer renders a deterministic illustrative room and object locally on a 2D canvas, and the `#showcase` section pairs instant responsive WebP posters (`poster-d.webp`, `poster-m.webp`) with a lazy-loaded, self-hosted Three.js stage and compressed GLB (`room-showcase.glb`) for scroll-driven daylight sun-angle, blackout studio lighting, and free 3D orbit. Both support keyboard controls, reduced motion, and off-screen animation suspension while keeping the strict self-only script CSP.

## Development

Use Node.js 22.19.0 or later (required by the pinned Wrangler CLI):

```sh
cd landing
npm ci
npm run check
npm run dev
```

No build step, app signing, API keys, or cloud credentials are needed to preview the site. Wrangler serves it locally at http://localhost:8787.

## Deploy

```sh
cd landing
npm ci
npm run check
npm run deploy
```

Authenticate Wrangler using `CLOUDFLARE_API_TOKEN` in the environment (never commit it). The configuration targets account `9174824ca8823e7be0176079b0ea4221`, Worker `lidar-scanner-landing`, and custom domain `lidar.johnny-co.tech`. Wrangler manages its DNS and certificate. This is separate from the scan-sharing and storage Workers and their R2 data.

Responses set `Cache-Control: public, max-age=0, must-revalidate, no-transform` to prevent the parent zone’s automatic Web Analytics script injection without changing analytics on other sites. The restrictive self-only script CSP remains intact. See [Cloudflare’s automatic setup documentation](https://developers.cloudflare.com/web-analytics/get-started/#sites-proxied-through-cloudflare).

## Content

Capabilities follow the root README and app source. Gaussian splatting and robotics are explicitly marked in development and link to their implementation PRs. The modular Feature Marketplace is planned. Update those labels when the respective features are released. The install CTA points to the Xcode installation guide, not an unavailable App Store download.

Run the live UI checks at both desktop and mobile sizes, including scene controls, all four toolkit tabs and keyboard navigation, FAQ expansion, mobile navigation, reduced-motion handling, links, browser errors, and unknown-path 404 responses.
