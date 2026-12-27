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

---

## Fitur IDE / LSP

Jika kamu memiliki language server terpasang (`ols`, `pyright`, `rust-analyzer`, `gopls`, `clangd`, dll.):

| Tombol / Perintah | Fungsi |
| --- | --- |
| Auto-popup / `Ctrl-n` / `Ctrl-p` (Insert) | **Popup autocomplete** (dari LSP, *fallback* ke kata di buffer). Muncul otomatis saat ngetik (debounce ~100 ms; `Tab` terima, `Down`/`Up` navigasi, `Enter` terima jika sudah navigasi, `Esc` tutup). Atur mode lewat `set auto-complete auto|manual|off` |
| `gd` atau `:lsp-def` | *Go to definition* (kembali dengan `Ctrl-o`) |
| `ga` atau `:lsp-fix` | Jalankan *code action / quick fix* |
| `K` atau `:lsp-hover` | Tampilkan dokumentasi / tipe simbol di bawah kursor |
| `:lsp-diag` | Lihat daftar error & warning (juga tampil sebagai *inline virtual text*) |
| `:fmt` atau `:lsp-fmt` | Format file lewat LSP (bisa otomatis via `set format-on-save on`) |
| `:lsp-rename <nama>` | Rename simbol di seluruh proyek dengan preview konfirmasi |
| `:lsp` / `:lsp-stop` | Mulai / hentikan language server (otomatis jika `set lsp-auto on` + `lsp .ext cmd`) |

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
