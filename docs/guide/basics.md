# 1. Dasar-Dasar `tzt`

← [Daftar Isi](../guide.md) | Lanjut: [Edit Kode & Pencarian →](code-editing.md)

---

## Build & Menjalankan

```sh
# Build versi rilis (paling cepat)
./build.sh build src/tzt -o:speed -out:build/tzt

# Buka satu file
./build/tzt README.md

# Buka sebuah folder
./build/tzt packages/
```

---

## Mengenal 3 Mode Utama

Jika kamu baru pertama kali memakai editor bergaya Vim, cukup hafalkan 3 mode ini:

| Mode | Fungsi | Cara Masuk | Kembali ke Normal |
| --- | --- | --- | --- |
| **Normal** | Navigasi, hapus, copy, paste, jalankan perintah (mode awal) | *(default)* | — |
| **Insert** | Mengetik teks biasa seperti Notepad / VS Code | `i`, `a`, `o`, `c` | Tekan **`Esc`** |
| **Visual** | Memblok/memilih teks sebelum dihapus atau dicopy | `v` (huruf), `V` (baris) | Tekan **`Esc`** |

---

## Simpan & Keluar (Normal Mode)

Ketik `:`, tulis perintahnya, lalu tekan `Enter`:

| Perintah | Arti |
| --- | --- |
| `:w` | Simpan file (*write*) |
| `:q` | Keluar (*quit*) — ditolak jika ada perubahan belum disimpan |
| `:wq` atau `:x` | Simpan lalu keluar |
| `:q!` | Keluar paksa **tanpa** menyimpan |
| `:e namafile` | Buka file lain |
| `:42` | Lompat langsung ke baris 42 |

---

## Navigasi Dasar

| Tombol | Gerakan |
| --- | --- |
| `h` `j` `k` `l` | Kiri, Bawah, Atas, Kanan (tombol panah juga bisa) |
| `w` / `b` / `e` | Maju per kata / mundur per kata / akhir kata |
| `0` / `$` | Awal baris / akhir baris |
| `gg` / `G` | Paling atas file / paling bawah file |
| `Ctrl-d` / `Ctrl-u` | Scroll turun / naik setengah layar |
| `f<huruf>` / `t<huruf>` | Lompat ke / tepat sebelum `<huruf>` di baris ini |
| `%` | Lompat ke kurung pasangan `( )`, `[ ]`, `{ }` |

### Riwayat Lompatan (*Jump List*)
- **`Ctrl-o`** → balik ke posisi sebelum lompat (*older*)
- **`Ctrl-i`** → maju lagi (*newer*)
- **`Ctrl-^`** → bolak-balik cepat antara file aktif dan file sebelumnya

---

## Edit Dasar, Undo & Clipboard

| Tombol | Aksi |
| --- | --- |
| `i` / `I` | Mulai mengetik sebelum kursor / di awal baris |
| `a` / `A` | Mulai mengetik setelah kursor / di akhir baris |
| `o` / `O` | Buat baris baru di bawah / di atas lalu mengetik |
| `x` / `dd` | Hapus 1 huruf / hapus 1 baris (`3dd` hapus 3 baris) |
| `yy` | Copy 1 baris |
| `p` / `P` | Paste setelah / sebelum kursor |
| `"ayy` / `"ap` | Copy ke / paste dari **named register** (`"a`–`"z`; huruf besar `"A`–`"Z` untuk *append*) |
| `"+p` / `"+P` | Paste dari **clipboard sistem** (yang dicopy di aplikasi lain) |
| `u` / `Ctrl-r` | Undo / Redo — riwayat undo disimpan otomatis antar sesi di `~/.local/state/tzt/undo/` |
| `.` | Ulangi perubahan terakhir |

**Clipboard sistem:**
- `y` selalu ikut mengisi clipboard sistem, jadi hasilnya bisa dipaste di aplikasi lain. Pengecualiannya named register (`"ayy`).
- Yang dihapus (`d`, `x`, `c`) tidak mengisinya. Kalau memang mau, pakai `"+d`.
- Drag mouse memblok teks, dan teksnya langsung tercopy saat tombol dilepas. Dari mode Insert, setelah itu kembali ke Insert.
- `"+p` bertanya dulu ke terminal. Ghostty bisa meminta izin (`clipboard-read`). Selama menunggu, tombol yang kamu tekan ditahan; `Esc` membatalkan.
- Di mode Insert, tombol paste terminal (`Cmd-V`) juga bisa dipakai.

---

## Opsi Konfigurasi (`:set` dan `~/.config/tzt/config`)

Kamu bisa mengubah opsi langsung saat runtime lewat `:set` atau menyimpannya secara permanen di `~/.config/tzt/config` (pakai sintaks `set <opsi> <nilai>`):

| Perintah | Fungsi |
| --- | --- |
| `:set` | Lihat nilai opsi saat ini |
| `:set tab-width <1..16>` | Atur lebar tab (default `8`) |
| `:set expandtab on\|off` | Pakai spasi saat menekan `Tab` atau indent `>`/`<` |
| `:set relative-number on\|off` | Tampilkan nomor baris relatif di gutter (baris kursor tetap absolut) |
| `:set wrap on\|off` | Baris panjang dilipat per kata (`on`, default) atau di-scroll horizontal (`off`) |
| `:set auto-pair on\|off` | Kurung dan tanda kutip ditutup otomatis saat mengetik (`on`, default). Lihat [Kurung Otomatis](code-editing.md#kurung-otomatis) |
| `:set decor on\|off` | File Markdown (`.md`, sampai 64 KB) dan percakapan agent ditampilkan rapi: judul, list, tabel, kotak kode, diagram Mermaid, dan [gambar](#gambar) (`on`, default), atau persis seperti teksnya (`off`). Isi file tidak berubah. Teks aslinya hanya terlihat di baris yang sedang diketik (mode Insert) |
| `:set emoji on\|off` | Pakai emoji sebagai penanda di percakapan agent (`on`, default), atau tanda satu kolom (`off`) |

### Gambar

Gambar PNG dan JPEG tampil di tiga tempat: file gambar yang dibuka (`:e foto.png`), baris Markdown yang isinya hanya `![keterangan](foto.png)`, dan gambar yang dikirim agent.

- Di kitty dan Ghostty gambarnya tampil asli. Di terminal lain, juga di dalam tmux, tampil sebagai blok berwarna.
- Gambar dari internet tidak diunduh. Yang tampil hanya keterangannya dan `not downloaded`.
- Tingginya paling banyak 20 baris (40 kalau file gambarnya sendiri yang dibuka), dan tidak lebih dari jumlah huruf di baris Markdown-nya.
- File gambar yang berubah di disk dibaca lagi setelah `:e`, atau saat teks baru menyebut file itu.
- Kalau tidak bisa ditampilkan, alasannya ada di sebelah keterangan. JPEG jenis *progressive* belum didukung.

### Mengganti tombol (`map`)

Baris `map <MODE> <tombol> <pengganti>` di file config selalu menang atas tombol bawaan:

```text
map INSERT jk <Esc>
map NORMAL gb :open<Space>blame://{file}<CR>
```

- Mode: `NORMAL`, `INSERT`, `VISUAL`, `V-LINE`, `V-BLOCK`.
- Nama tombol: `<Esc>` `<CR>` `<Tab>` `<Space>` `<BS>` `<Del>` `<Up>` `<Down>` `<Left>` `<Right>` `<Home>` `<End>` `<PageUp>` `<PageDown>`, `<C-x>` untuk Ctrl, `<C-Space>`, dan `<lt>` untuk karakter `<`.

### Mengganti warna (`color`)

Baris `color <peran> <teks> <latar> [gaya...]` di file config mengganti warna bawaan. Warna adalah nomor palet 256, `-` berarti bawaan terminal, dan gaya adalah `bold`, `dim`, `italic`, `underline`, atau `reverse`:

```text
color mode_insert 16 114 bold
color status_place 176 236
```

| Bagian | Peran |
| --- | --- |
| Status bar | `status`, `status_strong` (nama file dan posisi), `status_notice`, `status_place` (branch git) |
| Mode di status bar | `mode_command`, `mode_insert`, `mode_visual` |
| Nomor baris | `gutter`, `gutter_current` (baris kursor) |
| Tanda git | `sign_add`, `sign_change`, `sign_delete` |
| Kode | `keyword`, `string_lit`, `comment`, `number`, `type_name`, `function`, `diag_error`, `diag_warn` |
| Markdown | `heading`, `strong`, `code`, `link`, `rule` (garis dan kotak) |
| Percakapan agent | `mine` (kamu), `theirs` (agent), `faint` (pikiran dan output), `good`, `warn`, `bad` |
| Lainnya | `selection`, `match`, `cursor`, `border`, `popup`, `popup_selected`, `error` |

---

← [Daftar Isi](../guide.md) | Lanjut: [Edit Kode & Pencarian →](code-editing.md)
