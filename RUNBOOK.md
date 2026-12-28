# OPERATIONAL RUNBOOK — ORDER PROCESSING ENGINE

## 1. Peta Arsitektur & Inventaris Port
| Layanan       | Image / Sumber                 | Port Internal | Port Eksternal |
|---------------|--------------------------------|---------------|----------------|
| frontend      | order-frontend:<tag> (nginx)   | 80            | 8080           |
| api           | order-api:<tag>                | 3000          | 3000           |
| worker        | order-api:<tag>                | -             | -              |
| postgres      | postgres:16-alpine             | 5432          | - (internal)   |
| redis         | redis:7-alpine                 | 6379          | - (internal)   |
| prometheus    | prom/prometheus:v3.5.0         | 9090          | 9090           |
| grafana       | grafana/grafana:12.1.0         | 3000          | 3001           |
| alertmanager  | prom/alertmanager:v0.28.1      | 9093          | 9093           |
| cadvisor      | gcr.io/cadvisor/cadvisor:v0.52.1 | 8080        | - (internal)   |
| node-exporter | prom/node-exporter:v1.9.1      | 9100          | - (internal)   |

Alur: Push/PR → CI → DevSecOps → Docker Build → CD (self-hosted runner) → Migrasi → Monitoring & Alert.
Image disimpan di Docker lokal, tanpa registry eksternal.

## 2. Prosedur Deployment Standar (Rilis SemVer)
1. Buka Pull Request ke `main`, pastikan CI Gate dan DevSecOps Gate hijau.
2. Squash and Merge, lalu pastikan runner aktif (`~/actions-runner/run.sh`).
3. `git checkout main && git pull`
4. `git tag -a vX.Y.Z -m "chore(release): ..." && git push origin vX.Y.Z`
5. Pantau workflow CD. Migrasi SQL berjalan otomatis saat container `api` menyala.
6. Verifikasi: `curl -i http://localhost:3000/healthz/ready` mengembalikan HTTP 200.

## 3. Prosedur Disaster Recovery & Rollback (< 3 Menit)
1. Cek versi stabil terakhir: `cat ~/.last_good_release`
2. Jalankan dari folder repositori (ganti 1.0.0 sesuai hasil langkah 1):
   ```bash
   IMAGE_TAG=1.0.0 docker compose -f deployments/docker-compose.yml up -d --no-deps --wait api worker frontend
   ```
3. Verifikasi: `curl -i http://localhost:3000/healthz/ready` (HTTP 200).
4. Pastikan image benar: `docker compose -f deployments/docker-compose.yml ps`

**DILARANG** menjalankan `docker compose down -v`, karena menghapus volume PostgreSQL.
Rollback tidak membatalkan migrasi database.

## 4. Panduan Triage Alert (Incident Response)
- **HighCpuUtilization (>80%)**: cek panel RPS dan CPU di Grafana, lalu `docker compose -f deployments/docker-compose.yml logs --tail=100 api`. Jika terjadi setelah rilis baru, lakukan rollback.
- **HighMemoryHeap (>850MB)**: cek tren heap (indikasi memory leak), lalu `docker compose -f deployments/docker-compose.yml restart api`.
- **ApiServiceDown**: cek `docker compose -f deployments/docker-compose.yml ps` dan `logs api`. Jika log berisi `password authentication failed`, samakan secret `POSTGRES_PASSWORD` dengan `deployments/.env`.

## 5. Pencatatan Insiden & Post-Mortem (Blameless)

### Uji beban Flash Sale
- Tanggal Pengujian : 28 Desember 2026
- MTTD (Deteksi)    : ± 1 menit (beban ± 14:27 WITA, FIRING 14:28 WITA)
- Puncak            : ± 330 RPS, CPU > 100%, heap ± 110 MB
- Akar Penyebab     : simulasi beban (autocannon pada GET /api/v1/orders dan endpoint cpu-stress)

### Uji rollback
- Waktu             : 15:08:56 WITA
- MTTR (Pemulihan)  : 10,1 detik (v1.1.0 → v1.0.0, hingga HTTP 200)

### Insiden deploy v1.1.0
- Waktu             : ± 15:01 WITA
- Dampak            : container api unhealthy, workflow CD gagal
- Akar Penyebab     : secret `POSTGRES_PASSWORD` di GitHub tidak cocok dengan password database
- Pemulihan         : kembali ke image 1.0.0, perbaiki secret, jalankan ulang CD (berhasil)
- Tindak lanjut     : verifikasi secret sebelum rilis; pertimbangkan rollback otomatis di CD