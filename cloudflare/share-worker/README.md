# Online sharing

The app's **Share Online** button publishes the model and returns a link that anyone can open without an account. In the app, open **Settings → Online Sharing** and enter the upload token once. The app defaults to [the hosted Worker](https://lidar-scan-share.1155194577.workers.dev); set an alternate HTTPS URL and its own token there to use another deployment.

Room, object and space scans use USDZ; print previews can supply a GLB, an STL and the original USDZ when available. The Worker also accepts standalone OBJ geometry (not external materials). The viewer uses Three.js with orbit and zoom controls, and offers AR Quick Look on supported Apple browsers if the share includes a USDZ. Uploads stay in the private R2 bucket until the operator deletes the corresponding objects; the viewer and asset URLs are public to anyone who obtains them. Deleting a local scan does not remove the hosted copy.

## Deploy or test

From this directory, use Node.js 22+ and authenticate Wrangler with a Cloudflare token permitted to deploy Workers and manage the R2 bucket:

```sh
npx wrangler@4.167.0 r2 bucket create lidar-scan-share-models
npx wrangler@4.167.0 deploy
npx wrangler@4.167.0 secret put UPLOAD_TOKEN
node --test worker.test.mjs
```

Choose a strong random upload token, keep it out of the repository and distribute it only to people allowed to upload. Use a different token for other deployments.

`POST /api/upload` requires `Authorization: Bearer <token>`. Upload a raw file with the `X-Model-Format` header, or use multipart fields named `glb`, `usdz`, `obj`, or `stl` (at most one file per format). The request limit is 40 MiB total including multipart overhead. Files that fail a format check return HTTP 415; OBJ uploads must include a vertex within the first 64 KiB. The response contains `{id, url}`. Open the URL (`/m/<id>`) in a browser; it loads the files from `/f/<id>/model.<format>`.
