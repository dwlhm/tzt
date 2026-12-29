# 3. Folder, Split, Buffer, LSP & Syntax

← [Edit Kode & Pencarian](code-editing.md) | [Daftar Isi](../guide.md) | Lanjut: [Git di `tzt` →](../git.md)

---

## File Manager Sebagai Buffer (`-`)

Tekan **`-`** di Normal mode untuk membuka folder tempat file saat ini berada.

| Tombol | Aksi di Buffer Folder |
| --- | --- |
| `Enter` | Buka file atau masuk ke subfolder di baris kursor |
| `-` | Naik satu level ke folder induk (*parent*) |
| `Esc` | Tutup buffer folder dan kembali ke file sebelumnya |

**Mengelola file cukup dengan mengedit teksnya**, lalu jalankan **`:w`** (`tzt` menampilkan rencana perubahan dan menunggu konfirmasi **`y`**):
- **Rename:** ubah nama file pada barisnya.
- **Buat baru:** tulis baris baru berisi nama file (akhiri dengan `/` untuk membuat folder).
- **Copy:** duplikat baris (`yy` lalu `p`) dan beri nama baru.
- **Hapus:** hapus barisnya (`dd`) — dipindahkan ke trash (`~/.local/state/tzt/trash`), bukan dihapus permanen.

Copy dan rename hanya berlaku di dalam satu daftar. Baris dari folder lain, atau dari daftar yang sudah ditutup, ditolak saat `:w`.

Kalau isi folder berubah dari luar, daftar yang belum kamu edit ikut diperbarui sendiri. Daftar yang sedang kamu edit tidak disentuh.

---

## File Berubah di Luar `tzt`

`tzt` memantau file yang terbuka, misalnya saat `git checkout`, formatter, atau AI agent mengubahnya:

| Kondisi buffer | Yang terjadi |
| --- | --- |
| Tidak ada perubahan yang belum disimpan | Dimuat ulang otomatis; kursor dan scroll tetap di tempat, `u` mengembalikan teks lama |
| Ada perubahan yang belum disimpan | Teksmu **tidak pernah disentuh**. Status bar menampilkan `[changed outside, see :changes]` sampai kamu menyelesaikannya, dan `:w` menolak menimpa |
| File dihapus di luar | Teks tetap ada, status bar menampilkan `[removed outside]`; `:w!` menulisnya lagi |
| File jadi lebih besar dari 64 MiB | Tidak dimuat sendiri; `:e` memuatnya |

Cara menyelesaikan konflik:
- **`:changes`** — lihat beda antara file di disk (`-`) dan teksmu (`+`). `Enter` melompat ke baris itu, `Esc` menutup.
- **`:w!`** — pakai teksmu, timpa yang di disk.
- **`:e!`** — pakai yang di disk (`u` masih mengembalikan teksmu).

---

## Session

Saat keluar, `tzt` mencatat file yang terbuka, posisi kursor, dan susunan split **per folder kerja**. Teks yang belum disimpan tidak ikut dicatat.

| Perintah | Fungsi |
| --- | --- |
| `:session` | Buka lagi session terakhir di folder ini |
| `set session on` (di config) | Otomatis, hanya saat `tzt` dibuka **tanpa argumen** |

- File yang sudah hilang dilewati dan disebut di baris pesan; panelnya diberikan ke panel sebelah.
- Membuka satu file saja (misalnya pesan commit lewat `git commit`) tidak menimpa session yang isinya lebih banyak.
- File session disimpan di `~/.local/state/tzt/session` dan aman dihapus.

---

## Split Window

| Perintah / Tombol | Fungsi |
| --- | --- |
| `:sp [file]` | Belah layar horizontal (atas-bawah) |
| `:vsp [file]` | Belah layar vertikal (kiri-kanan) |
| `Ctrl-w h/j/k/l` | Pindah fokus ke panel kiri / bawah / atas / kanan (atau langsung `Ctrl-h/j/k/l`) |
| `Ctrl-w >` / `<` | Perlebar / persempit panel aktif (mendukung count, mis. `10 Ctrl-w >`) |
| `Ctrl-w +` / `-` | Perpanjang / perpendek tinggi panel aktif |
| `Ctrl-w =` | Samakan ulang rasio semua panel |
| `Ctrl-w q` | Tutup panel aktif |
| `Ctrl-w o` atau `:only` | Tutup semua panel lain, sisakan panel aktif |

---

## Daftar Buffer Terbuka

| Perintah / Tombol | Fungsi |
| --- | --- |
| `:ls` atau `:buffers` | Lihat daftar buffer terbuka (`Enter` untuk berpindah) |
| `:b <nama/nomor>` | Pindah ke buffer tertentu |
| `:bd` (`:bd!` paksa) | Tutup buffer saat ini |
| `Ctrl-^` | Bolak-balik cepat ke buffer sebelumnya |
| `:recent` | Daftar file yang terakhir dibuka, juga dari sesi lain (`Enter` untuk membuka) |

`:recent` menyimpan 200 file terakhir di `~/.local/state/tzt/recent`. File yang sudah tidak ada tidak ditampilkan.

---

## Mencari Perintah dan Tombol

| Perintah | Fungsi |
| --- | --- |
| `:commands` | Daftar semua perintah beserta penjelasannya |
| `:keys` | Daftar semua tombol, termasuk yang kamu buat sendiri di config |

`Enter` pada satu baris menulis perintahnya di command line; belum ada yang dijalankan sampai kamu menekan `Enter` lagi. Pakai `gF` untuk menyaring daftarnya, `Esc` untuk menutupnya.

---

## Fitur IDE / LSP

Jika kamu memiliki language server terpasang (`ols`, `pyright`, `rust-analyzer`, `gopls`, `clangd`, dll.):

| Tombol / Perintah | Fungsi |
| --- | --- |
| Auto-popup / `Ctrl-n` / `Ctrl-p` (Insert) | **Popup autocomplete** (dari LSP, *fallback* ke kata di buffer). Muncul otomatis saat ngetik (debounce ~100 ms; `Tab` terima, `Down`/`Up` navigasi, `Enter` terima jika sudah navigasi, `Esc` tutup). Atur mode lewat `set auto-complete auto|manual|off` |
| `gd` atau `:lsp-def` | *Go to definition*, tepat di kolomnya (kembali dengan `Ctrl-o`) |
| `gr` atau `:lsp-refs` | Daftar semua pemakaian simbol di bawah kursor |
| `:symbols` | Daftar simbol di file ini (anak simbol menjorok ke dalam) |
| `:symbols <kata>` | Cari simbol di seluruh project |
| `]d` / `[d` | Lompat ke error/warning berikutnya / sebelumnya dan tampilkan pesannya (bisa pakai hitungan: `3]d`) |
| Ngetik argumen fungsi (Insert) | **Signature help**: satu baris berisi parameter fungsi, yang sedang diisi digarisbawahi. Muncul di atas baris kursor (di bawahnya jika kursor di baris teratas), bisa tampil bersama popup completion, hilang saat `Esc` atau keluar dari kurung |
| `ga` atau `:lsp-fix` | Jalankan *code action / quick fix*. Yang mengubah file lain ditampilkan dulu di buffer `[fix]` |
| `K` atau `:lsp-hover` | Tampilkan dokumentasi / tipe simbol di bawah kursor |
| `:lsp-diag` | Daftar error & warning semua file yang dilaporkan server, juga yang tidak sedang dibuka; error lebih dulu (di file yang terbuka juga tampil sebagai *inline virtual text*) |
| `:fmt` atau `:lsp-fmt` | Format file lewat LSP (bisa otomatis via `set format-on-save on`) |
| `:lsp-rename <nama>` | Rename simbol di seluruh proyek. Jika file lain ikut berubah, daftarnya tampil di buffer `[rename]` |
| `:lsp` / `:lsp <command>` | Mulai language server untuk file ini, atau pakai command lain untuk ekstensi file ini |
| `:lsp-stop` (`:lsp-stop!` semua) | Hentikan language server file ini. Dari buffer tanpa server (misalnya daftar), semua dihentikan |

Hasil `gr`, `:symbols`, dan `:lsp-diag` adalah buffer teks biasa dengan baris `path:baris: isi`: `Enter` membuka tempatnya, tepat di kolomnya, `Esc` menutup. Path di dalam direktori kerja ditulis relatif.

`[rename]` dan `[fix]` belum mengubah apa pun: `:w` lalu `y` menulis semua file sekaligus. Semuanya diperiksa dulu, dan `:w` ditolak tanpa menulis apa pun jika:

- salah satu file terbuka dengan perubahan yang belum disimpan (simpan dulu, lalu `:w` lagi di daftar);
- isi file di disk bukan lagi teks yang dikenal server, atau berubah sejak ditanyakan (jalankan perintahnya lagi);
- salah satu file hilang atau tidak bisa ditulis.

### Beberapa server sekaligus

Setiap pasangan (command, root project) punya server sendiri, jadi file Go dan C, atau dua project yang berbeda, bisa dibuka bersamaan. Command dipilih dari ekstensi file (`lsp .ext command` di config), root dicari ke atas dari letak file, tidak pernah melewati direktori yang berisi `.git`:

| Bahasa | Penanda root, dari yang diutamakan |
| --- | --- |
| Odin | `ols.json`, `odinfmt.json` |
| Rust | `Cargo.lock`, `Cargo.toml` |
| Go | `go.work`, `go.mod` |
| Python | `pyrightconfig.json`, `pyproject.toml`, `setup.py`, `setup.cfg`, `requirements.txt` |
| C / C++ | `compile_commands.json`, `compile_flags.txt`, `.clangd` |
| JS / TS | `tsconfig.json`, `jsconfig.json`, `package.json` |
| Semua | `.git`; jika tidak ada satu pun, direktori kerja |

File di luar direktori kerja yang tidak punya penanda (misalnya header sistem yang dibuka lewat `gd`) ikut server sejenis yang terakhir ditanya.

`set lsp-auto on` memulai server saat file dibuka. Server yang mati, gagal, atau dihentikan **tidak** dimulai ulang otomatis: jalankan `:lsp`. Server lain tidak terganggu. Permintaan yang tidak didukung server menghasilkan pesan, dan jawaban yang datang setelah teksnya berubah dibuang. File di atas 1 MiB tidak dikirim ke server.

Jika language server mendukung **`textDocument/semanticTokens/full`**, `tzt` otomatis menambahkan pewarnaan semantik di atas syntax highlighter bawaan.

---

## Custom Syntax Highlighting (Tanpa Recompile)

Selain 9 bahasa bawaan (Odin, C/C++, Rust, Go, Python, JS/TS, Shell, JSON, Nix), kamu bisa menambah atau meng-override bahasa apa saja dengan menaruh file `.conf` di `~/.config/tzt/syntax/` (atau `$TZT_SYNTAX_DIR`):

```ini
ext = .zig .zon
line-comment = //
block-comment = false
single-quote = char
pascal-types = true
keywords = align allowzero and ...
types = anyerror bool u8 usize ...
```

Untuk membuat `.conf` otomatis dari grammar Tree-sitter yang sudah ada:

```sh
python3 scripts/ts2tzt.py /path/ke/tree-sitter-zig --ext .zig,.zon -o ~/.config/tzt/syntax/zig.conf
```

---

← [Edit Kode & Pencarian](code-editing.md) | [Daftar Isi](../guide.md) | Lanjut: [Git di `tzt` →](../git.md)
