# Panduan Menggunakan `tzt`

`tzt` adalah text editor terminal bergaya Vim yang cepat dan ringan.
Satu prinsip utamanya: **semuanya adalah teks di dalam buffer**—file kode, folder (`-`), status Git (`gs`), riwayat commit (`gh`), dan daftar buffer (`:ls`) semuanya bisa kamu navigasi dengan tombol yang sama.

Isi sebuah buffer ada dua macam:

- **Draft**: teks milikmu. Bisa diedit, dan `:w` menjalankannya. Contohnya file, folder, status Git, dan prompt agent.
- **Readout**: teks milik program. Bisa dibaca, dicari, disalin, dan di-`Enter`, tapi tidak bisa diedit. Contohnya diff, riwayat commit, `:ls`, dan riwayat percakapan agent. Status line menampilkan `[readout]` kalau seluruh buffer begitu. `:w <nama>` menyimpan salinannya sebagai file biasa.

## Daftar Panduan (Baca Berurutan untuk Pemula)

1. **[Dasar-Dasar `tzt`](guide/basics.md)** — Build & jalankan, mengenal 3 mode (Normal/Insert/Visual), simpan & keluar, navigasi dasar, edit teks, named registers, persistent undo, opsi `:set`, dan clipboard sistem.
2. **[Edit Kode & Pencarian](guide/code-editing.md)** — Rumus `operator + objek`, **structural editing** (`af`/`if`, `ac`/`ic`, `ao`/`io`, `aa`/`ia`, incremental selection `+`/`-`, `]f`/`[f`, `]c`/`[c`), smart indent, shell filter (`:!`/`!<motion>`), komentar, fuzzy picker (`Ctrl-p`), dan cari di file/proyek (`/`/`:find`/`:grep`).
3. **[Folder, Split, Buffer, LSP & Syntax](guide/workspace.md)** — File manager berbasis buffer (`-`), split window & resize (`:sp`/`:vsp`, `Ctrl-w >/< /+/- /=`), manajemen buffer (`:ls`/`:b`/`:bd`), fitur IDE/LSP (`gd`, `ga`, `:fmt`, popup completion, semantic tokens), dan custom syntax `.conf` + `scripts/ts2tzt.py`.
4. **[Git di `tzt`](git.md)** — Status & staging (`gs`), riwayat commit (`gh`), diff, dan kelola branch (`:Gbranch`).
5. **[Custom CLI Sources](sources.md)** — Menambahkan sumber data CLI sendiri sebagai buffer.
6. **[Coding Agent](agent.md)** — Ngobrol dengan coding agent (ACP) sebagai buffer, kirim konteks (`Ctrl-g s`), jawab izin (`Ctrl-g p`), review & undo perubahan per giliran (`Ctrl-g r` / `Ctrl-g u`).

---

## Cheat Sheet 1 Menit

```text
Keluar & Simpan :  :w (simpan)   :wq (simpan+keluar)   :q! (keluar tanpa simpan)
Mode            :  i (ketik)     Esc (kembali Normal)  v / V (blok teks)
Gerak           :  h j k l       w b (kata)   gg G (awal/akhir)   Ctrl-d/u (scroll)
Edit Cepat      :  dd (hapus baris)   yy p (copy-paste)   u / Ctrl-r (undo/redo)
Edit Kode       :  daf/dif (fungsi)  dac/dic (type)  dao/dio (if/for)  daa/cia (arg)
Visual Expand   :  v lalu + / - (expand / shrink seleksi struktural bertahap)
Shell & Filter  :  :!cmd (output buffer)   :r !cmd (sisip)   !ip sort (pipe filter)
Cari & Pilih    :  /pola (file)   Ctrl-p / :pick (fuzzy file)   :find   :grep
Hasil Cari      :  g/ (grep)   g* (kata ini)   ]q [q (hasil lain)   gb (daftar)   gF (saring)
Cari Perintah   :  :commands   :keys   :recent (file terakhir)
Autocomplete    :  Otomatis muncul saat ketik (Tab terima, ↑/↓ pilih) atau Ctrl-n/p; :set auto-complete auto|manual|off
Navigasi Proyek :  - (folder)     gs (Git status)   gh (Git log)   Ctrl-^ (file lalu)
Opsi Cepat      :  :set tab-width 4   :set expandtab on   :set relative-number on   :set wrap off
```

> **Aturan emas pemula:** kalau bingung sedang di mode apa, tekan **`Esc`** — kamu selalu kembali dengan aman ke **Normal mode**.
