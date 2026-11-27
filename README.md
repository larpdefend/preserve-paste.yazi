# preserve-paste.yazi

Плагин для Yazi: вставка «как `rsync -a`» вместо встроенного `paste`.

Нужен, когда важно сохранить **все** метаданные, а не только mtime файлов:
даты каталогов, владельца/группу (при запуске от root), ACL и xattr, а также
symlink’и и special-файлы.

## Что уже умеет встроенный Yazi (проверено на 26.9.1)

| Что | Встроенный copy | Встроенный move (та же ФС) | Встроенный move (между ФС) |
| --- | --- | --- | --- |
| mtime/atime файлов | ✅ | ✅ (rename) | ✅ |
| права (mode) файлов | ✅ | ✅ | ✅ |
| mtime каталогов | ❌ (ставится текущее время) | ✅ | ❌ |
| mode каталогов | ❌ (755 по umask) | ✅ | ❌ |
| owner/group | ❌ | ✅ | ❌ |
| xattr/ACL | ❌ | ✅ | ❌ |
| hardlink’и | ❌ (копируются как обычные файлы) | ✅ | ❌ |

То есть если вопрос только про **даты файлов** — в 26.9.1 ничего делать не нужно:
`y`/`x` + `p` уже сохраняют mtime. Если нужен полный аналог `rsync -a` —
используйте этот плагин.

## Установка

Вручную (работает с любым Git-хостингом):

```bash
# GitHub
git clone git@github.com:larpdefend/preserve-paste.yazi.git \
  ~/.config/yazi/plugins/preserve-paste.yazi

# или Forgejo
git clone ssh://forgejo@git.shellgod.icu/larpattack/preserve-paste.git \
  ~/.config/yazi/plugins/preserve-paste.yazi
```

Через `ya pkg` (GitHub-репозиторий должен называться `preserve-paste.yazi`):

```bash
ya pkg add larpdefend/preserve-paste
```

> **Важно:** `ya pkg` сам добавляет `.yazi` к имени репозитория и клонирует
> `https://github.com/larpdefend/preserve-paste.yazi.git`. Если репозиторий
> называется просто `preserve-paste`, команда упадёт с запросом пароля/404.
> Переименуйте его в GitHub: **Settings → General → Repository name →
> `preserve-paste.yazi` → Rename**.

> **Почему не `ya pkg add` с Forgejo?** В Yazi 26.9.1 URL зашит в коде:
> `https://github.com/{owner}/{repo}.yazi.git` (`yazi-cli/src/package/dependency.rs`).
> Поэтому `ya pkg add ssh://...` пока не поддерживается. См. раздел
> «Установка с Forgejo» ниже.

### Если git просит `Username for 'https://github.com'`

Это не про SSH-ключ: `ya pkg` клонирует по HTTPS. GitHub отвечает `401`
(а не `404`) на несуществующие и приватные репозитории, поэтому git
включает интерактивный запрос логина. Скорее всего, репозиторий ещё не
переименован в `preserve-paste.yazi`.

Вариант без переименования — подменить HTTPS на SSH:

```bash
git config --global \
  url."git@github.com:larpdefend/preserve-paste.git".insteadOf \
  "https://github.com/larpdefend/preserve-paste.yazi.git"

# удалить неудачный клон из кэша, иначе ya pkg попробует сделать git pull
rm -rf ~/.cache/yazi/packages/49d1b685a9eef1b676a279b61cd31031

ya pkg add larpdefend/preserve-paste
```

После переименования репозитория в `preserve-paste.yazi` подмена не нужна —
публичный HTTPS-клон работает без логина.

Требования: `rsync` >= 3.1 в `PATH`, Yazi >= 26.8.15. Для прогресса на Unix
ещё нужен `bash` (на Windows прогресс автоматически отключается).

## Установка с Forgejo

`ya pkg` умеет только GitHub, но конкретный URL можно подменить через
git-конфиг:

```bash
git config --global \
  url."ssh://forgejo@git.shellgod.icu/larpattack/preserve-paste.git".insteadOf \
  "https://github.com/larpattack/preserve-paste.yazi.git"

ya pkg add larpattack/preserve-paste
```

После этого `ya pkg list`, `upgrade` и `delete` работают как обычно, но
`package.toml` с `use = "larpattack/preserve-paste"` будет корректен только
на машинах с таким же `insteadOf`. Для переносимой конфигурации нужен
GitHub-зеркало или ручной `git clone`.

## Настройка

`~/.config/yazi/keymap.toml`:

```toml
[[mgr.prepend_keymap]]
on   = "p"
run  = "plugin preserve-paste"
desc = "Paste with rsync -a"
```

С ACL/xattr и перезаписью (аналог встроенного `P`):

```toml
[[mgr.prepend_keymap]]
on   = "P"
run  = "plugin preserve-paste -- --force --xattrs"
desc = "Paste with rsync -aAX (overwrite/merge)"
```

`y` и `x` остаются встроенными: плагин читает `cx.yanked` и `cx.yanked.is_cut`.

Дополнительные аргументы:

```toml
# аналог встроенного P: перезаписывать файлы и сливать каталоги
run = "plugin preserve-paste -- --force"

# без прогресса в header
run = "plugin preserve-paste -- --no-progress"

# ограничить скорость (KB/s), полезно на больших файлах
run = "plugin preserve-paste -- --bwlimit=5000"

# всё вместе
run = "plugin preserve-paste -- --force --xattrs --bwlimit=5000"
```

## Поведение

- Всегда копирует в текущий каталог (`cwd`), даже если курсор стоит
  на другом каталоге. Чтобы вставить внутрь каталога — сначала войдите в него.
- Каталог копируется как каталог (`cwd/A`), а не его содержимое.
- `p` — как встроенный `p`: никогда не перезаписывает. Если имя занято,
  выбирается `name_1`, `name_2`, ... по той же схеме, что у Yazi
  (`a_1.txt`, `foo.tar_1.gz`, `A.B_1` для каталогов).
- `P` / `--force` — как встроенный `P`: перезаписывает файлы, сливает
  каталоги, а если источник уже лежит на месте назначения — пропускает его.
- `x` + `p` — сначала пробует `rename()` (в пределах одной ФС это мгновенно
  и сохраняет вообще всё: inode, hardlink’и, owner, xattr). Если ФС разные —
  fallback на `rsync -a` и `rm -rf` источника.
- Во время копирования в header показывается процент: `Copying 42%`.
  После завершения или ошибки индикатор убирается.
- После вставки курсор наводится на последний успешно вставленный элемент.
- Вставка каталога в самого себя запрещена.
- Поддерживаются только локальные пути. Для remote — `WayneKent/rsync-paste`
  или `GianniBYoung/rsync`.

## Ограничения

- Прогресс на Unix работает через `bash`-обёртку: rsync разделяет обновления
  символом `\r`, а Yazi читает строки по `\n`. Обёртка превращает `\r` в `\n`.
  Если `bash` нет — используйте `--no-progress`.
- На Windows прогресс отключается автоматически.
- `--no-inc-recursive` (нужен, чтобы `progress2` показывал общий процент,
  а не проценты по каталогам) отключает инкрементальную рекурсию rsync.
  На очень больших деревьях старт может быть чуть медленнее.
- `rsync -a` не включает `-A` (ACL) и `-X` (xattr); для них есть флаг
  `--xattrs`.
- Владелец/группа сохраняются только при запуске Yazi от root (или с
  `sudo`-обёрткой); обычный пользователь не может сделать `chown`.

## Документация (выдержки)

### Yazi: `fs.copy` / `fs.rename`

> `copy(from, to)`
>
> Copy a file from the source `from`, to the destination `to`:
>
> ```lua
> local len, err = fs.copy(Url("/tmp/src.txt"), Url("/tmp/dest.txt"))
> ```
>
> Note that:
> - This function will overwrite the destination file.
> - This function follows symbolic links for both `from` and `to`.
>
> `rename(from, to)`
>
> - This function will overwrite the destination.
> - This function does not work if `from` and `to` are on different file systems.
>   To move files across file systems, use a combination of `fs.copy()` and
>   `fs.remove()`.

Источник: <https://yazi-rs.github.io/docs/plugins/utils>

Важно: `fs.copy()` в Lua API — это не то же самое, что встроенный paste;
он не даёт выставить mtime. Поэтому плагин вызывает внешний `rsync`.

### Yazi: `cx.yanked`

> ### `yanked`
>
> Yanked files.
>
> | | |
> | --- | --- |
> | Type | `mgr::Yanked` |
>
> `mgr::Yanked`:
> - `is_cut` (boolean) — whether in cut mode
> - `__len(self)` — number of yanked files
> - `__pairs(self)` — iterate over the yanked `File`s

Источник: <https://yazi-rs.github.io/docs/plugins/context>

### Yazi: `File`

> `url` — URL of the file (`Url`)
>
> `cha` — `Cha` of the file
>
> `cha.is_dir` — whether the file is a directory (boolean)

Источник: <https://yazi-rs.github.io/docs/plugins/types>

### Yazi: аргументы плагина

> `plugin test -- foo --bar --baz=qux` запустит плагин `test` с аргументами
> `foo --bar --baz=qux`.
>
> ```lua
> return {
>   entry = function(self, job)
>     ya.dbg(job.args[1])  -- "foo"
>     ya.dbg(job.args.bar) -- true
>     ya.dbg(job.args.baz) -- "qux"
>   end,
> }
> ```

Источник: <https://yazi-rs.github.io/docs/plugins/overview>

### Yazi: `Command`

> ```lua
> local child, err = Command("ls")
>   :arg { "-a", "-l" }
>   :stdout(Command.PIPED)
>   :spawn()
> ```
>
> `status()` — executes the command as a child process, waiting for it to
> finish and collecting its exit status.

Источник: <https://yazi-rs.github.io/docs/plugins/utils#Command>

### rsync: что входит в `-a`

`-a` = `-rlptgoD`:

- `-r` — recursive
- `-l` — copy symlinks as symlinks
- `-p` — preserve permissions
- `-t` — preserve modification times
- `-g` — preserve group
- `-o` — preserve owner (только root)
- `-D` — devices and special files

`-a` **не** включает:

- `-A` — ACL
- `-X` — extended attributes
- `-H` — hard links
- `-S` — sparse

`--remove-source-files` удаляет только успешно переданные не-каталоги;
пустые каталоги-источники остаются. Поэтому для cut плагин после успешного
`rsync` делает `rm -rf` исходников.

Источник: <https://download.samba.org/pub/rsync/rsync.1>

## Проверка

```bash
mkdir -p /tmp/src/dir /tmp/dst
echo hi > /tmp/src/dir/a.txt
chmod 750 /tmp/src/dir
touch -d '2001-02-03 04:05:06' /tmp/src/dir/a.txt
touch -d '2002-03-04 05:06:07' /tmp/src/dir

yazi /tmp/src       # y на dir, перейти в /tmp/dst, p
stat -c '%n %y %a' /tmp/dst/dir /tmp/dst/dir/a.txt
```

Ожидаемо: в header видно `Copying N%`, а у каталога и файла сохранены
и mtime, и mode.

## Лицензия

MIT — см. [LICENSE](LICENSE).
