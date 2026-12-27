# Panduan Menggunakan `tzt`

`tzt` adalah text editor terminal bergaya Vim yang cepat dan ringan.
Satu prinsip utamanya: **semuanya adalah teks di dalam buffer**—file kode, folder (`-`), status Git (`gs`), riwayat commit (`gh`), dan daftar buffer (`:ls`) semuanya bisa kamu navigasi dan edit dengan tombol yang sama.

## Daftar Panduan (Baca Berurutan untuk Pemula)

1. **[Dasar-Dasar `tzt`](guide/basics.md)** — Build & jalankan, mengenal 3 mode (Normal/Insert/Visual), simpan & keluar, navigasi dasar, edit teks, undo, dan clipboard sistem.
2. **[Edit Kode & Pencarian](guide/code-editing.md)** — Rumus `operator + objek`, **structural editing** per fungsi (`af`/`if`) & argumen (`aa`/`ia`), lompat antar fungsi (`]f`/`[f`), komentar, dan cari di file/proyek (`/`/`:find`/`:grep`).
3. **[Folder, Split, Buffer & LSP](guide/workspace.md)** — File manager berbasis buffer (`-`), split window (`:sp`/`:vsp`), manajemen buffer (`:ls`/`:b`/`:bd`), dan fitur IDE/LSP (`gd`, `ga`, `:fmt`).
4. **[Git di `tzt`](git.md)** — Status & staging (`gs`), riwayat commit (`gh`), diff, dan kelola branch (`:Gbranch`).
5. **[Custom CLI Sources](sources.md)** — Menambahkan sumber data CLI sendiri sebagai buffer.

---

## Cheat Sheet 1 Menit

```text
Keluar & Simpan :  :w (simpan)   :wq (simpan+keluar)   :q! (keluar tanpa simpan)
Mode            :  i (ketik)     Esc (kembali Normal)  v / V (blok teks)
Gerak           :  h j k l       w b (kata)   gg G (awal/akhir)   Ctrl-d/u (scroll)
Edit Cepat      :  dd (hapus baris)   yy p (copy-paste)   u / Ctrl-r (undo/redo)
Edit Kode       :  daf/dif (fungsi)   daa/cia (argumen)   ]f/[f (lompat fungsi)
Cari            :  /pola (file)   n/N (next/prev)   :find (file)   :grep (proyek)
Navigasi Proyek :  - (folder)     gs (Git status)   gh (Git log)   Ctrl-^ (file lalu)
```

> **Aturan emas pemula:** kalau bingung sedang di mode apa, tekan **`Esc`** — kamu selalu kembali dengan aman ke **Normal mode**.
