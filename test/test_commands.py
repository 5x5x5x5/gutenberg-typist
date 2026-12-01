"""Core commands and :GT publish, without network access."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class CommandTests(unittest.TestCase):
    def run_vim(self, directory, commands, env=None):
        script = directory / 'commands.vim'
        result_file = directory / 'errors.json'
        script.write_text('\n'.join([
            'set nocompatible encoding=utf-8',
            f'let &runtimepath = {json.dumps(str(ROOT))} . "," . &runtimepath',
            f'let g:gt_data_dir = {json.dumps(str(directory / "data"))}',
            'runtime plugin/gt.vim', *commands,
            f'call writefile([json_encode(v:errors)], {json.dumps(str(result_file))})',
            'if !empty(v:errors) | cquit | endif', 'qa!',
        ]))
        result = subprocess.run(['vim', '-Nu', 'NONE', '-i', 'NONE', '-n', '-es', '-S', str(script)],
                                capture_output=True, text=True, env=env, timeout=15)
        self.assertEqual(result.returncode, 0,
                         (result_file.read_text() if result_file.exists() else '') + result.stderr)

    def test_unicode_queries_and_every_command_is_a_gt_subcommand(self):
        with tempfile.TemporaryDirectory() as name:
            self.run_vim(Path(name), [
                "call assert_equal('caf%C3%A9%20%E2%80%94', gt#util#UriEncode('café —'))",
                "call assert_equal('', gt#util#UriEncode(''))",
                "call assert_equal(['GT'], getcompletion('GT', 'command'))",
                "call assert_true(index(gt#Complete('', 'GT ', 3), 'publish') >= 0)",
            ])

    def test_publish_reports_failed_transport_and_rejected_upload(self):
        for status, body, expected in [
            (22, '{"new_sessions":1}', 'Publish failed: curl failed (exit 22)'),
            (0, '{"error":"bad token"}', 'Publish failed: bad token'),
            (0, 'not json', 'Publish failed: unexpected response'),
        ]:
            with self.subTest(status=status), tempfile.TemporaryDirectory() as name:
                directory = Path(name)
                executable = directory / 'curl'
                executable.write_text('#!/usr/bin/env python3\nimport sys\n'
                                      f'print({body!r})\nsys.exit({status})\n')
                executable.chmod(0o755)
                env = dict(os.environ, PATH=str(directory) + os.pathsep + os.environ['PATH'])
                self.run_vim(directory, [
                    "let g:gt_hub_url = 'https://guild.invalid'",
                    "let g:gt_hub_token = 'fake-test-token'",
                    "call gt#storage#SaveSession(1, {'offset': 1})",
                    'GT publish', 'sleep 500m',
                    f"call assert_match('{expected}', execute('messages'))",
                    "call assert_notmatch('GT: Published', execute('messages'))",
                ], env)

    def test_starter_book_is_fetched_once_and_reports_failure(self):
        book = ('*** START OF THE PROJECT GUTENBERG EBOOK ***\\nMarley was dead\\n'
                '*** END OF THE PROJECT GUTENBERG EBOOK ***')
        for status, expected in [(0, 'A Christmas Carol is ready'),
                                 (6, 'Could not fetch a starter book: curl: (6) no host')]:
            with self.subTest(status=status), tempfile.TemporaryDirectory() as name:
                directory = Path(name)
                executable = directory / 'curl'
                executable.write_text(
                    '#!/usr/bin/env python3\nimport sys\n'
                    f'open({str(directory / "calls")!r}, "a").write(sys.argv[-1] + "\\n")\n'
                    f'if {status}: sys.exit(print("curl: (6) no host", file=sys.stderr) or {status})\n'
                    f'print("{book}")\n')
                executable.chmod(0o755)
                env = dict(os.environ, PATH=str(directory) + os.pathsep + os.environ['PATH'])
                self.run_vim(directory, [
                    'call gt#FetchStarter()', 'sleep 500m',
                    f"call assert_match('{expected}', execute('messages'))",
                    'call gt#FetchStarter()', 'sleep 500m',
                    f"call assert_equal({1 if status else 0}, empty(gt#storage#ListCachedBooks()))",
                    *([] if status else ["call assert_equal('Marley was dead', gt#storage#LoadBookText(46))"]),
                ], env)
                calls = (directory / 'calls').read_text().splitlines()
                self.assertEqual(calls, ['https://www.gutenberg.org/cache/epub/46/pg46.txt'] * (2 if status else 1))


if __name__ == '__main__':
    unittest.main()
