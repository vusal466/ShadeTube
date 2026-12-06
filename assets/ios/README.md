# iPad app files

- `cacert.pem`: Mozilla's CA bundle as published by curl (https://curl.se/ca/cacert.pem, last modified 2026-12-03,
  SHA-256 `e356a5219f234da64b8589947e3a6f1ed9fc0906358c8d354d804bf3c0ff2f12`, checked against
  https://curl.se/ca/cacert.pem.sha256). libcurl (OpenSSL) reads it through `CURLOPT_CAINFO`; the iOS build has no
  system CA path. To update: download both files, compare, replace this one and the checksum above.
- `fonts.conf`: fontconfig's configuration (system fonts and the generic families).
