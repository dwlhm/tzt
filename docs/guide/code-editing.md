# 2. Edit Kode & Pencarian

← [Dasar-Dasar](basics.md) | [Daftar Isi](../guide.md) | Lanjut: [Folder, Split, Buffer & LSP →](workspace.md)

---

## Rumus Cepat: `[Operator] + [Target]`

Di Normal mode, kamu bisa menggabungkan **aksi** dengan **target** apa saja:

- **Operator (aksi):** `d` (hapus), `c` (ganti & masuk Insert), `y` (copy), `>` / `<` (indent), `!` (filter lewat shell command)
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

### C. Type / Struct / Class (`ac` / `ic`) & Control Block (`ao` / `io`)
- **`ac` / `ic`** — seluruh / isi blok `struct`, `enum`, `union`, `class`, `interface`, `trait`, `impl`.
- **`ao` / `io`** — seluruh / isi blok kontrol `if`, `else`, `for`, `while`, `switch`, `match`, `try`, `catch`.

### D. Lompat Antar Fungsi & Type (`]f` / `[f`, `]c` / `[c`)
- **`]f`** / **`[f`** → lompat ke header fungsi **berikutnya** / **sebelumnya** (mendukung count, mis. `2]f`)
- **`]c`** / **`[c`** → lompat ke deklarasi `struct`/`enum`/`class` **berikutnya** / **sebelumnya**
- **`Ctrl-o`** → balik ke posisi sebelum lompat

### E. Incremental Structural Selection (Visual Mode)
Di Visual mode (`v`), kamu bisa memperluas atau memperkecil blok seleksi secara bertahap mengikuti struktur kode (kata → argumen/string/kurung → blok kontrol → fungsi → type → seluruh file):
- **`+`** atau **`Enter`** → perluas seleksi satu tingkat (*expand*)
- **`-`** atau **`Backspace`** → kembalikan ke tingkat sebelumnya (*shrink*)

### F. Smart Block Indent
Di Insert mode, menekan `Enter` setelah pembuka blok (`{`, `(`, `[`, `:`) otomatis menambah 1 tingkat indentasi (menghormati `expandtab` & `tab-width`), dan mengetik `}` di awal baris otomatis menggeser balik (*dedent*) 1 tingkat.

---

## Perintah Shell & Pipe Filter

| Perintah / Tombol | Fungsi |
| --- | --- |
| `:!cmd` | Jalankan perintah shell secara asinkron; output tampil di buffer `[shell]` (`Esc` untuk menutup) |
| `:r !cmd` | Sisipkan output perintah shell tepat di bawah baris kursor (1 langkah undo atomik) |
| `!!` / `!<motion>` / Visual `!` | Pipe baris terpilih ke `stdin` perintah shell dan ganti dengan `stdout` (mis. `!ip sort`); jika exit code ≠ 0, teks tidak diubah |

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
- **`Ctrl-p`** atau **`:pick [pola]`** → **interactive fuzzy file picker**: ketik huruf parsial untuk menyaring secara langsung, `Up`/`Down` (`Ctrl-p`/`Ctrl-n`) memilih, `Enter` membuka, `Esc` menutup.
- **`:find [pola]`** → daftar file proyek di buffer `[find]` (`Enter` untuk membuka).
- **`:grep <pola>`** → cari teks di seluruh proyek di buffer `[grep]` (`Enter` untuk lompat ke file & baris; edit isi buffer lalu `:w` untuk *project-wide replace* dengan preview).

---

← [Dasar-Dasar](basics.md) | [Daftar Isi](../guide.md) | Lanjut: [Folder, Split, Buffer & LSP →](workspace.md)
