# Cloud storage

The iOS app uploads scans and recordings to the private R2 bucket `lidar-scan-storage` through short-lived presigned URLs from this Worker, and later fetches them back with presigned GET URLs. The bucket stays private: only holders of a signed URL can read or write an object, and each URL expires.

## Deploy or test

From this directory, use Node.js 22+ and authenticate Wrangler with a Cloudflare token permitted to deploy Workers and manage the R2 bucket:

```sh
npm install
npx wrangler@4.167.0 r2 bucket create lidar-scan-storage
npx wrangler@4.167.0 secret put UPLOAD_TOKEN
npx wrangler@4.167.0 secret put R2_ACCESS_KEY_ID
npx wrangler@4.167.0 secret put R2_SECRET_ACCESS_KEY
npx wrangler@4.167.0 secret put R2_ACCOUNT_ID
npx wrangler@4.167.0 deploy
node --test worker.test.mjs
```

`UPLOAD_TOKEN` is the bearer token the app sends; create the R2 credentials (`R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`) as an R2 API token with object read and write access, and use your account ID for `R2_ACCOUNT_ID`. Keep all of them out of the repository.

## API

`POST /sign` requires `Authorization: Bearer <UPLOAD_TOKEN>` and a JSON body:

```json
{ "key": "room/scan.usdz", "method": "PUT", "expiresIn": 900 }
```

- `key` is required and must look like `<kind>/<name>.<ext>`, where `kind` is `room`, `object`, `space`, `record`, `photo`, `face` or `sketch`, and `ext` is `usdz`, `stl`, `zip` or `glb`. Names are 1–200 characters from letters, digits, spaces, and `. ( ) _ -`, in any position. Paths with `..`, a leading `/`, or control characters are rejected.
- `method` is `PUT` (default), `GET` or `DELETE`.
- `expiresIn` is seconds, rounded and clamped to 60–604800 (7 days) for `GET` and 60–900 (15 minutes) for `PUT` and `DELETE`; a non-number is a `400`. It defaults to 900 for `PUT` and `DELETE` and 3600 for `GET`.

The response is `{ url, key, method, expiresAt }` with `Cache-Control: no-store`. Send the upload body to `url` with `PUT`, fetch `url` for a download, or call `url` with `DELETE` to remove the object. Errors are `401` for a missing or wrong token, `400` for a bad key, method or body, `405` for a non-POST request, `404` for unknown paths, and `500` when signing fails (for example missing R2 secrets).
