# Security Policy

## 脆弱性の報告

脆弱性を見つけた場合は、公開の Issue ではなく、GitHub の **Private vulnerability reporting** で報告してください。

- リポジトリの **Security** タブ → **Report a vulnerability**

受け取ったら内容を確かめ、修正と公開の時期をご連絡します。

## 対象

| 対象 | サポート |
|---|---|
| `develop` と最新のリリース（`v*` のタグ） | ✅ |
| それより古いリリース | ❌（最新に上げてください） |

## 利用者へのお願い

- このモジュールと Actions は、GCP の強い権限を持つ Service Account（project factory）を扱います。Service Account の鍵（JSON）は作らず、Workload Identity Federation を使ってください。
- Terraform の provider は、利用する側の `.terraform.lock.hcl` で版を固定してください。
- Actions は、タグかコミットの SHA で固定して使うのを推奨します。
