# Laporan Praktikum Individu Pertemuan 14 — DevOps

**Integrasi Pipeline End-to-End, Audit Arsitektur, dan Operational Runbook**

| | |
|---|---|
| Nama | Rosan Kelvino |
| NIM | 42430025 |
| Tanggal Pengujian | 28 Desember 2026 |
| Repositori | https://github.com/RosanKelvino/order-processing-engine |

## 1. Pendahuluan

Studi kasus praktikum ini adalah persiapan Flash Sale Akhir Tahun pada Order Processing Engine, dengan proyeksi lonjakan permintaan hingga 5 kali lipat. Kode awal berasal dari seed project `tiers-undiknas/seed-project-devops`, yang berisi aplikasi tanpa konfigurasi DevOps.

| Target | Hasil |
|---|---|
| Pipeline aman (coverage ≥ 70%, 0 leak, 0 high/critical) | Tercapai pada PR #1 |
| Lonjakan terpantau dan alert FIRING terkirim | Tercapai |
| Rollback di bawah 3 menit tanpa menghapus volume | Tercapai, 10,1 detik |
| Dokumentasi operasional | [RUNBOOK.md](RUNBOOK.md) |

## 2. Arsitektur Sistem

```mermaid
flowchart LR
  U[Pengguna] --> F[frontend Nginx :8080]
  F --> A[api Express :3000]
  A --> P[(PostgreSQL)]
  A --> R[(Redis)]
  R --> W[worker BullMQ]
  W --> P
  M[Prometheus :9090] --> A
  M --> C[cAdvisor]
  M --> N[node-exporter]
  M --> AM[Alertmanager] --> D[Discord]
  G[Grafana :3001] --> M
```

Alur rilis: Push/PR → CI → DevSecOps → Docker Build → CD → Migrasi → Monitoring dan Alert.

### Penyesuaian karena tanpa VPS
- CD memakai self-hosted runner di WSL sebagai pengganti deploy SSH.
- Image disimpan di Docker lokal, tanpa registry eksternal.
- Terraform dan Ansible menargetkan Docker lokal.

## 3. Audit Repositori

```text
.github/workflows/   ci.yml, devsecops.yml, cd.yml
backend/             API, worker, migrasi, test, Dockerfile
frontend/            SPA, Nginx, test, Dockerfile
deployments/         docker-compose.yml, monitoring/
infra/               terraform/, ansible/
docs/evidence/       bukti pengujian
```

File `.env`, `*.tfstate`, `*.tfvars`, `*.pem`, dan URL webhook dikecualikan lewat `.gitignore`. Password untuk Ansible disimpan di `vault.yml` yang dienkripsi Ansible Vault. Akhiran baris diseragamkan menjadi LF lewat `.gitattributes`.

## 4. Kontainerisasi

- Backend dan frontend memakai **multi-stage build**.
- Container backend berjalan sebagai user `node` (non-root), dan npm dihapus dari image runtime.
- API dan worker memakai image yang sama dengan perintah berbeda.
- PostgreSQL, Redis, dan API memiliki healthcheck. Data disimpan di named volume.
- Migrasi database berjalan otomatis sebelum API menyala.

## 5. CI dan DevSecOps

| Workflow | Pemeriksaan |
|---|---|
| CI Gate | ESLint, test backend dan frontend, verifikasi Docker build |
| DevSecOps Gate | Gitleaks, npm audit (level high), Trivy untuk kedua image |

Hasil test lokal: 62 test backend dan 5 test frontend lolos.

| Metrik coverage backend | Hasil | Ambang proyek |
|---|---|---|
| Lines | 92,94% | 75% |
| Branches | 76,82% | 70% |
| Functions | 80,00% | 75% |

Kerentanan high dan critical pada dependensi diselesaikan dengan memperbarui paket (antara lain Vitest ke versi 4). Masih ada 3 temuan moderate di backend. Action pihak ketiga dikunci ke SHA commit.

Trivy sempat gagal pada kedua image.

Setelah paket OS diperbarui (`apk upgrade`), Pull Request [#1](https://github.com/RosanKelvino/order-processing-engine/pull/1) lolos 6 pemeriksaan. Trivy memakai `ignore-unfixed`, sehingga CVE yang belum ada perbaikannya tidak dihitung.

**Bukti #1 — Pipeline hijau**

![Pipeline hijau](docs/evidence/01-pipeline-green.png)

## 6. Monitoring, Uji Beban, dan Alert

Prometheus mengambil metrik setiap 5 detik.

| Alert | Kondisi | Durasi |
|---|---|---|
| HighCpuUtilization | CPU API > 80% | 30 detik |
| HighMemoryHeap | Heap > 850 MB | 30 detik |
| ApiServiceDown | Target API tidak merespons | 30 detik |

**Bukti #2 — Prometheus targets**

Target `order-api`, `cadvisor`, dan `node-exporter` seluruhnya UP.

![Prometheus targets](docs/evidence/02-prometheus-up.png)

Beban dibuat dengan dua cara bersamaan:

```bash
npx -y autocannon -c 100 -d 150 http://localhost:3000/api/v1/orders
# ditambah 30 kali POST /api/v1/diagnostics/cpu-stress (durationMs 4000)
```

Permintaan `autocannon` adalah `GET`, sehingga yang diuji adalah pembacaan daftar order, bukan pembuatan order.

**Bukti #3 — Lonjakan di Grafana**

![Lonjakan di Grafana](docs/evidence/03-grafana-spike.png)

| Metrik | Sebelum beban | Puncak (perkiraan dari grafik) |
|---|---|---|
| RPS | 0,2 | 330 |
| CPU | mendekati 0% | di atas 100% |
| Memory heap | sekitar 20 MB | sekitar 110 MB |

Lonjakan CPU terutama berasal dari endpoint `cpu-stress`. Heap tetap jauh di bawah ambang 850 MB.

**Bukti #4 — Alert FIRING**

![Alert FIRING](docs/evidence/04-alert-firing.png)

MTTD sekitar 1 menit (beban 14:27:47, notifikasi 14:28 WITA). Alert kemudian berstatus RESOLVED setelah beban berhenti.

## 7. Continuous Deployment

Workflow `cd.yml` berjalan saat tag SemVer di-push: mencatat versi sebelumnya, membangun image, men-deploy, lalu memeriksa `/healthz/ready`.

| Tag | Keterangan |
|---|---|
| v1.0.0 | Baseline stabil |
| v1.1.0 | Menambahkan metadata versi pada `/healthz/live` |

Percobaan pertama gagal karena sintaks YAML.

Setelah diperbaiki, workflow berjalan tetapi deploy gagal karena container API unhealthy.

Log API menunjukkan `password authentication failed`. Setelah secret `POSTGRES_PASSWORD` diperbaiki dan CD dijalankan ulang, respons `/healthz/live` memuat `"version":"1.1.0"`.

## 8. Rollback

```bash
IMAGE_TAG=1.0.0 docker compose -f deployments/docker-compose.yml \
  up -d --no-deps --wait api worker frontend
```

Hasil pengujian pukul 15:08:56 WITA:

```text
HTTP/1.1 200 OK
{"status":"READY", ... "database":{"status":"UP"}, "redis":{"status":"UP"}}
MTTR: 10144 ms
order-processing-engine-api-1        order-api:1.0.0        Up (healthy)
order-processing-engine-frontend-1   order-frontend:1.0.0   Up
order-processing-engine-worker-1     order-api:1.0.0        Up
local   order-processing-engine_pgdata
```

MTTR **10,1 detik**, jauh di bawah target 3 menit. Volume PostgreSQL tetap ada. Rollback tidak membatalkan migrasi database.

## 9. Infrastructure as Code

- **Terraform** membuat satu jaringan Docker internal dan satu volume cadangan, terpisah dari stack aplikasi.
- **Ansible** menulis file `.env` dari Vault, menjalankan stack, dan memeriksa kesehatan API. Hasil: `ok=3 changed=2 failed=0`.

## 10. Kendala dan Analisis

| Kendala | Akar penyebab | Penyelesaian |
|---|---|---|
| `vitest` tidak dikenali di WSL | Memakai npm milik Windows | Memasang Node 24 dengan nvm |
| Trivy gagal | Kerentanan pada image | `apk upgrade` di Dockerfile |
| Compose gagal diparse | Kunci `image` ganda | Menulis ulang file Compose |
| `cd.yml` gagal diparse | Titik dua pada `run` satu baris | Memakai block scalar |
| Deploy v1.1.0 gagal | Secret password tidak cocok | Kembali ke 1.0.0, perbaiki secret, jalankan ulang |

Insiden deploy menunjukkan bahwa CD belum memiliki rollback otomatis. Pemulihan masih dilakukan manual.

## 11. Kesimpulan dan Saran

Pipeline, rilis, monitoring, alert, dan rollback berhasil diuji di lingkungan Docker lokal. Hasil ini belum mewakili server produksi.

Saran perbaikan:
- Rollback otomatis saat healthcheck CD gagal.
- Uji beban pada `POST /api/v1/orders`.
- Image disimpan di registry dan di-deploy ke server terpisah.
- Dashboard Grafana disimpan sebagai file provisioning.
