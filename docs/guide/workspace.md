# 3. Folder, Split, Buffer & LSP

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
| `Ctrl-w h/j/k/l` | Pindah fokus ke panel kiri / bawah / atas / kanan |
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
| `gd` atau `:lsp-def` | *Go to definition* (kembali dengan `Ctrl-o`) |
| `ga` atau `:lsp-fix` | Jalankan *code action / quick fix* |
| `:lsp-hover` | Tampilkan dokumentasi / tipe simbol di bawah kursor |
| `:lsp-diag` | Lihat daftar error & warning |
| `:fmt` atau `:lsp-fmt` | Format file lewat LSP |
| `:lsp-rename <nama>` | Rename simbol di seluruh proyek |
| `:lsp` / `:lsp-stop` | Mulai / hentikan language server |

---

← [Edit Kode & Pencarian](code-editing.md) | [Daftar Isi](../guide.md) | Lanjut: [Git di `tzt` →](../git.md)
