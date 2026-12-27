# 2. Edit Kode & Pencarian

← [Dasar-Dasar](basics.md) | [Daftar Isi](../guide.md) | Lanjut: [Folder, Split, Buffer & LSP →](workspace.md)

---

## Rumus Cepat: `[Operator] + [Target]`

Di Normal mode, kamu bisa menggabungkan **aksi** dengan **target** apa saja:

- **Operator (aksi):** `d` (hapus), `c` (ganti & masuk Insert), `y` (copy), `>` / `<` (indent)
- **Target umum (*text objects*):**
  - `iw` / `aw` — di dalam kata / satu kata beserta spasi
  - `ip` / `ap` — di dalam paragraf / satu paragraf
  - `i(` / `a(`, `i{` / `a{`, `i"` / `a"` — isi di dalam / termasuk kurung atau tanda kutip

Contoh: `ci"` (ganti teks di dalam tanda kutip), `di(` (hapus isi di dalam kurung), `gcc` (toggle komentar baris saat ini, atau `gc` saat memblok di Visual mode).

---

## Structural Editing: Fungsi & Argumen

`tzt` mendukung edit berbasis struktur fungsi dan argumen di bahasa berbasis `{ ... }` (Odin, C/C++, Rust, Go, JS/TS, Java, Zig, dll.) maupun berbasis indentasi (Python, Nim, YAML).

### A. Fungsi (`af` / `if`)
Taruh kursor **di mana saja** di dalam fungsi (termasuk di dalam `if` atau `for` bersarang):

| Tombol | Efek |
| --- | --- |
| `daf` | Hapus **seluruh fungsi** (*a function*: header + isi + `}`) |
| `dif` | Hapus **isi body fungsi saja** (*inside function*) |
| `yaf` / `yif` | Copy seluruh fungsi / isi fungsi |
| `caf` / `cif` | Ganti seluruh fungsi / isi fungsi |
| `vaf` / `vif` | Blok visual seluruh fungsi / isi fungsi |

```odin
// Sebelum (kursor di baris `return x`):
hitung :: proc(x: int) -> int {
    if x > 0 {
        return x
    }
    return 0
}

// Setelah tekan `dif`:
hitung :: proc(x: int) -> int {
}
```

### B. Argumen / Parameter (`aa` / `ia`)
Taruh kursor di dalam `(...)`—aman meski ada fungsi bersarang atau koma di dalam string:

| Tombol | Efek pada `foo(bar(1, 2), "a, b", third)` |
| --- | --- |
| `daa` | Hapus argumen + komanya: kursor di `bar` → `foo("a, b", third)` |
| `cia` | Ganti isi argumen saja: kursor di `"a, b"`, ketik `cia99<Esc>` → `foo(bar(1, 2), 99, third)` |
| `yaa` / `yia` | Copy argumen (dengan / tanpa koma) |
| `vaa` / `via` | Blok visual argumen |

### C. Lompat Antar Fungsi (`]f` / `[f`)
- **`]f`** → lompat ke header fungsi **berikutnya**
- **`[f`** → lompat ke header fungsi **sebelumnya**
- **`2]f`** / **`3[f`** → lompat 2 fungsi ke bawah / 3 fungsi ke atas
- **`Ctrl-o`** → balik ke posisi sebelum lompat

---

## Pencarian

### Di Dalam File Aktif
| Tombol / Perintah | Fungsi |
| --- | --- |
| `/kata<Enter>` | Cari `kata` ke bawah |
| `?kata<Enter>` | Cari `kata` ke atas |
| `n` / `N` | Lompat ke hasil berikutnya / sebelumnya |
| `*` | Cari kata yang sedang di bawah kursor |
| `:noh` | Bersihkan highlight hasil pencarian |

*Smart case:* semua huruf kecil cocok besar/kecil; jika ada huruf kapital, pencarian menjadi *case-sensitive*. Tekan **`Esc`** untuk membatalkan pencarian yang lama pada file sangat besar.

### Di Seluruh Proyek
- **`:find <pola>`** → cari nama file di proyek (`Enter` untuk membuka).
- **`:grep <pola>`** → cari teks di seluruh proyek (`Enter` pada hasil untuk langsung lompat ke file & baris).

---

← [Dasar-Dasar](basics.md) | [Daftar Isi](../guide.md) | Lanjut: [Folder, Split, Buffer & LSP →](workspace.md)
