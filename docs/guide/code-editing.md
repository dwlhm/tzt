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

## Surround: Kurung, Kutip & Tag di Sekitar Teks

| Tombol | Efek |
| --- | --- |
| `ys<target><tanda>` | Bungkus target: `ysiw)` pada `one` → `(one)` |
| `yss<tanda>` | Bungkus isi baris ini (`2yss}` dua baris) |
| `cs<lama><baru>` | Ganti: `cs"'` pada `"a"` → `'a'` |
| `ds<tanda>` | Buang: `ds)` pada `f(a)` → `fa` (`2ds)` pasangan kedua dari dalam) |
| `S<tanda>` (Visual) | Bungkus teks terpilih; di `V` tandanya ditaruh di baris sendiri |

- Tanda: `( ) [ ] { } < >`, kutip, atau tanda baca lain seperti `*`. Singkatan: `b` = `)`, `B` = `}`, `r` = `]`, `a` = `>`.
- Kurung **buka** memberi spasi di dalam (`ysiw(` → `( one )`), kurung **tutup** tidak.
- `t` atau `<` untuk tag: `ysiwtdiv>` → `<div>one</div>`. Akhiri dengan `>` atau `Enter`. Di `cst`, `Enter` mempertahankan atribut lama dan `>` membuangnya.
- *Text object* `it` / `at` memilih isi tag / tag beserta isinya.
- `.` mengulang, dan `u` membatalkannya sebagai satu langkah.

---

## Kurung Otomatis

Mengetik `(`, `[`, `{`, `"`, `'` atau `` ` `` juga menulis penutupnya (default; matikan dengan `:set auto-pair off`):

- mengetik penutupnya melewati yang sudah ada;
- `Backspace` di antara pasangan kosong menghapus keduanya;
- `Enter` di antara `{` dan `}` membuka blok dengan indentasinya.

Penutup tidak ditambahkan tepat di depan sebuah kata, untuk kutip setelah huruf (`don't`), dan untuk teks yang di-paste. `.` dan macro mengulang persis apa yang terjadi waktu direkam, termasuk teks yang kamu terima dari autocomplete dan snippet.

---

## Lipat Blok (*Fold*)

| Tombol (Normal) | Efek |
| --- | --- |
| `za` | Lipat blok di kursor, atau buka lipatannya |
| `zc` | Lipat; sekali lagi: blok di luarnya |
| `zo` | Buka satu lipatan (lipatan di dalamnya tetap tertutup) |
| `zM` / `zR` | Lipat semua blok / buka semua |

- Yang dilipat adalah blok `{ … }` atau blok indentasi (Python, YAML). Baris pertamanya tetap terlihat, dengan `··· 12 lines` di belakangnya.
- `dd`, `yy` dan operator baris lain pada lipatan mengenai seluruh isinya. Pencarian, lompatan atau edit ke dalam lipatan membukanya.
- Selama filter `gF` aktif, lipatan ditolak. `zc` melihat 128 KiB di sekitar kursor; `zM` bekerja sampai 256 MiB.

---

## Banyak Kursor

| Tombol | Efek |
| --- | --- |
| `Ctrl-n` (Normal, Visual) | Pilih kata di kursor; tekan lagi: tambah kursor di kecocokan berikutnya |
| `q` | Lewati kecocokan ini dan ambil yang berikutnya |
| `Q` | Buang kursor yang terakhir ditambahkan |
| `c` `d` `i` `a` `I` `A` lalu mengetik | Berlaku di semua kursor, satu langkah undo |
| `Esc` | Kembali ke satu kursor, juga langsung dari Insert |

- Contoh ganti nama: `Ctrl-n` `Ctrl-n` `Ctrl-n`, `c`, ketik nama baru, `Esc`.
- Paling banyak 200 kursor. Kecocokan dicari *case-sensitive* sampai 1 MiB ke depan. Kursor yang bertemu menjadi satu.
- Kurung otomatis bekerja di tiap kursor. Autocomplete dan snippet tidak: `Tab` selalu indentasi.
- `p`, `J`, `~`, `gc`, `>`, `<`, `!`, `r`, `ys`, `.`, `o`, `O` dan `@` ditolak dengan pesan selama ada beberapa kursor.
- Warnanya: peran `cursor` di tema.

---

## Snippet

Snippet adalah potongan kode dengan tempat-tempat yang diisi satu per satu. Asalnya dari language server (di popup ditandai `…`) atau dari file milikmu.

| Tombol (Insert) | Efek |
| --- | --- |
| `Tab` / `Shift-Tab` | Ke tempat berikutnya / sebelumnya |
| Mengetik | Mengganti isi awal yang tersorot; tempat dengan nomor yang sama ikut berubah |
| `Down` / `Up`, `Ctrl-n` / `Ctrl-p` | Memilih kalau tempat itu punya pilihan; `Enter` menutup daftarnya |
| `Esc` | Selesai |

Snippet juga selesai kalau kamu mengedit di luar tempat yang aktif atau sampai di `$0`. Klik di tempat lain tidak menghapus isi awal yang tersorot.

**Urutan arti `Tab`:** (1) terima pilihan di popup, (2) tempat berikutnya di snippet yang sedang diisi, (3) kembangkan snippet milikmu yang namanya tepat di depan kursor, (4) indentasi.

**Snippet sendiri** ditulis di `~/.config/tzt/snippets/<ekstensi>.json` dengan format VS Code, misalnya `go.json`:

```json
{
  "If error": {
    "prefix": "iferr",
    "body": ["if ${1:err} != nil {", "\treturn $1$0", "}"]
  }
}
```

- Bentuk yang dikenal: `$1`, `${1:isi awal}` (boleh bersarang), `${1|satu,dua|}`, `$0` untuk posisi akhir, dan `\$` untuk tanda dolar biasa.
- Variabel: `TM_FILENAME`, `TM_FILENAME_BASE`, `TM_DIRECTORY`, `TM_FILEPATH`, `TM_CURRENT_LINE`, `TM_CURRENT_WORD`, `TM_LINE_INDEX`, `TM_LINE_NUMBER`. Yang lain menjadi kosong atau isi awalnya.
- Transformasi seperti `${1/a/b/}` dibaca tetapi tidak dijalankan.
- File yang rusak dilaporkan dengan baris dan kolomnya. Menyimpannya di tzt langsung memuat ulang; perubahan dari luar terbaca setelah tzt dibuka lagi. Batasnya 1 MiB.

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
- **`:grep <pola>`** → cari teks di seluruh proyek di buffer `[grep]` (`Enter` untuk lompat tepat ke hasil pertama di baris itu; edit isi buffer lalu `:w` untuk *project-wide replace* dengan preview).
- **`g/`** → buka command line yang sudah berisi `:grep `, tinggal ketik polanya.
- **`g*`** → cari kata di bawah kursor di seluruh proyek; di Visual mode, cari teks terpilih persis seperti tertulis.

Ketiganya memakai [ripgrep](https://github.com/BurntSushi/ripgrep) (`rg`), yang harus terpasang (mis. `brew install ripgrep`). Aturan filenya sama:

- File yang cocok dengan `.gitignore` dilewati. File tersembunyi seperti `.github/` ikut dicari.
- `.git` selalu dilewati. Folder lain seperti `build` atau `node_modules` hanya dilewati kalau tertulis di `.gitignore`.
- Pengaturan `rg` pribadi (`RIPGREP_CONFIG_PATH`) tidak dipakai.

**Pola `:grep`** adalah regex dengan *smart case*. Pola yang diawali `-` tetap dianggap pola, bukan opsi.

**Batasi tempat** dengan ` -- ` di belakang pola, lalu path atau glob dipisah spasi:

```text
:grep TODO -- src docs         hanya di folder src dan docs
:grep TODO -- *.odin !*_test*  hanya file .odin, tanpa file test
:find config -- packages       file bernama "config" di dalam packages
```

- Path dengan spasi tidak bisa ditulis di sini; pakai glob seperti `my?folder/**`.
- Glob yang menyebut file yang di-ignore tetap menemukannya: `:find -- *.log`.
- Kalau polanya sendiri berisi ` -- `, tambahkan ` --` di akhir: `:grep a -- b --`.

**Hasil muncul selagi pencarian berjalan.** `Esc` menghentikannya dan hasil yang sudah ada tetap tinggal; `Esc` berikutnya menutup daftar. Pencarian baru menghentikan yang lama. Batasnya 10.000 hasil untuk `:grep` dan 100.000 file untuk `:find`/`:pick`; tzt memberi tahu kalau batas tercapai.

**Mengganti teks lewat `[grep]`** ditolak, tanpa menulis apa pun, jika:

- pencarian masih berjalan;
- file berubah atau hilang sejak pencarian (cari ulang dulu, `:w!` tidak memaksa);
- file sedang terbuka dengan perubahan yang belum disimpan;
- barisnya lebih dari 4096 byte, sehingga di daftar hanya tampil sebagian (diapit `…`).

Baris yang dihapus dari daftar berarti "jangan ubah".

### Menyusuri Hasil

| Tombol / Perintah | Fungsi |
| --- | --- |
| `]q` / `[q` | Buka hasil berikutnya / sebelumnya dari daftar terakhir (mendukung count, mis. `3]q`) |
| `gb` | Kembali ke daftar terakhir |
| `gF` atau `:filter [pola]` | Tampilkan hanya baris yang cocok |

"Daftar terakhir" adalah daftar tempat, seperti `[grep]` dan `[find]`, yang paling akhir kamu lihat. Daftar yang sudah ditutup tidak dihitung.

`gF` bekerja di semua buffer, juga folder dan Git. Filter hanya mengubah tampilan: `:w` tetap melihat seluruh teks. Status line menampilkan filter yang aktif; `gF` lalu `Enter` tanpa pola menghapusnya. `]q`/`[q` melewati baris yang tersembunyi.

---

← [Dasar-Dasar](basics.md) | [Daftar Isi](../guide.md) | Lanjut: [Folder, Split, Buffer & LSP →](workspace.md)
