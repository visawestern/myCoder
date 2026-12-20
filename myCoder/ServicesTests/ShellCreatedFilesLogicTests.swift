import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга улучшений, п. 7.4: какие файлы shell-команда создаёт явно.
@Suite("Shell: созданные файлы для результатов хода")
struct ShellCreatedFilesLogicTests {

    private func created(_ command: String) -> [String] {
        ShellCreatedFilesLogic.candidatePaths(in: command, homeDirectory: "/Users/me")
    }

    @Test("Токенизатор: кавычки, экранирование и дескрипторы")
    func tokenizerQuotesEscapesAndDescriptors() {
        let tokens = ShellWordTokenizer.tokens(in: #"echo "a b" 'c d' e\ f > "out file.txt" 2>&1"#)
        #expect(tokens == [
            .word(ShellWord(text: "echo")), .word(ShellWord(text: "a b")),
            .word(ShellWord(text: "c d")), .word(ShellWord(text: "e f")),
            .redirect(">"), .word(ShellWord(text: "out file.txt")),
            .redirect(">&"), .word(ShellWord(text: "1")),
        ])
    }

    @Test("Токенизатор: подстановки и тильда помечаются")
    func tokenizerMarksExpansionsAndTilde() {
        let tokens = ShellWordTokenizer.tokens(in: #"touch "$OUT" ~/a '~/b' x$(date).log"#)
        #expect(tokens == [
            .word(ShellWord(text: "touch")),
            .word(ShellWord(text: "$OUT", isExpandable: true)),
            .word(ShellWord(text: "~/a", startsWithTilde: true)),
            .word(ShellWord(text: "~/b")),
            .word(ShellWord(text: "x$(date).log", isExpandable: true)),
        ])
    }

    @Test("Перенаправления: запись в файл — да, ввод и копия дескриптора — нет")
    func redirections() {
        #expect(created("echo hi > a.txt") == ["a.txt"])
        #expect(created("echo hi >> \"log 1.txt\" 2> err.log") == ["log 1.txt", "err.log"])
        #expect(created("make &> build.log; ls >| list.txt") == ["build.log", "list.txt"])
        #expect(created("sort < in.txt > out.txt 2>&1") == ["out.txt"])
        #expect(created("cat <<< \"x\" > o.txt") == ["o.txt"])
        #expect(created("run >&2").isEmpty)
    }

    @Test("Here-doc: тело — данные, а не команды; комментарий не исполняется")
    func heredocAndComments() {
        #expect(created("cat > x.md <<'EOF'\n> not a redirect.txt\nEOF\ntouch y.md") == ["x.md", "y.md"])
        #expect(created("cat <<-END > z.md\n\t> no.txt\n\tEND\n") == ["z.md"])
        #expect(created("touch a.txt # > b.txt") == ["a.txt"])
    }

    @Test("touch, tee, dd и обёртки sudo/env")
    func simpleCreators() {
        #expect(created("touch -t 202601010000 stamp.txt") == ["stamp.txt"])
        #expect(created("echo hi | tee -a \"log 1.txt\" log2.txt") == ["log 1.txt", "log2.txt"])
        #expect(created("dd if=/dev/zero of=blob.bin bs=1k count=1") == ["blob.bin"])
        #expect(created("sudo FOO=1 touch z.txt") == ["z.txt"])
        #expect(created("grep -o foo bar.txt").isEmpty)
    }

    @Test("cp/mv/ln: назначение — файл или папка, -t задаёт папку")
    func copyDestinations() {
        #expect(created("cp a.txt \"dest dir/\"") == ["dest dir/", "dest dir/a.txt"])
        #expect(created("mv old.txt new.txt") == ["new.txt", "new.txt/old.txt"])
        #expect(created("cp -t out a.txt b.txt") == ["out", "out/a.txt", "out/b.txt"])
        #expect(created("install -m 644 tool.sh bin/tool") == ["bin/tool", "bin/tool/tool.sh"])
        #expect(created("cp only-one.txt").isEmpty)
    }

    @Test("Флаги файла вывода у curl/wget/компиляторов, архивы, медиа")
    func outputFlagsAndArchives() {
        #expect(created("curl -L -o \"page 1.html\" https://example.com") == ["page 1.html"])
        #expect(created("curl --output=data.json https://example.com") == ["data.json"])
        #expect(created("wget -O out.zip https://example.com") == ["out.zip"])
        #expect(created("gcc -oapp main.c && swiftc main.swift -o bin/tool") == ["app", "bin/tool"])
        #expect(created("tar -czf \"архив 1.tgz\" src") == ["архив 1.tgz"])
        #expect(created("tar xzf a.tgz").isEmpty)
        #expect(created("zip -r site public") == ["site", "site.zip"])
        #expect(created("ffmpeg -i in.mov -y \"out clip.mp4\"") == ["out clip.mp4"])
    }

    @Test("cd внутри команды меняет папку, неизвестная папка отключает относительные пути")
    func directoryChanges() {
        #expect(created("cd 'sub dir' && touch a.txt") == ["sub dir/a.txt"])
        #expect(created("cd /abs && touch b") == ["/abs/b"])
        #expect(created("cd .. && touch d") == ["../d"])
        #expect(created("cd $X && touch c && touch /tmp/q") == ["/tmp/q"])
    }

    @Test("Тильда раскрывается, в кавычках — буквальна; подстановки и шаблоны не путь")
    func tildeAndImplicitPaths() {
        #expect(created("touch ~/Desktop/r.txt '~/lit.txt'") == ["/Users/me/Desktop/r.txt", "~/lit.txt"])
        #expect(created("touch $HOME/a *.txt \"$OUT\" b{1,2}.txt ~other/x").isEmpty)
        #expect(created("echo x > \"$OUT\" && echo y > /dev/null").isEmpty)
    }
}
