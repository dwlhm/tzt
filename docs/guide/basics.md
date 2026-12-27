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
| `"+y` / `"+p` | Copy ke / paste dari **clipboard sistem** (antar aplikasi) |
| `u` / `Ctrl-r` | Undo / Redo |
| `.` | Ulangi perubahan terakhir |

---

← [Daftar Isi](../guide.md) | Lanjut: [Edit Kode & Pencarian →](code-editing.md)
