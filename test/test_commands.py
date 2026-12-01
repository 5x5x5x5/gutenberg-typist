"""Core commands and :GT publish, without network access."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class CommandTests(unittest.TestCase):
    def run_vim(self, directory, commands, env=None, vim='vim'):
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
        result = subprocess.run([vim, '-Nu', 'NONE', '-i', 'NONE', '-n', '-es', '-S', str(script)],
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

    def test_plain_gt_opens_the_bundled_book_then_continues_it(self):
        with tempfile.TemporaryDirectory() as name:
            directory = Path(name)
            # No curl on PATH: the first session must need no network at all.
            env = dict(os.environ, PATH=str(directory))
            vim = shutil.which('vim')
            self.run_vim(directory, [
                'GT', 'sleep 50m',
                'call assert_true(gt#engine#IsActive())',
                "call assert_equal('A CHRISTMAS CAROL', gt#engine#GetState().source_lines[0])",
                "call assert_equal(['A Christmas Carol'], map(gt#storage#ListCachedBooks(), 'v:val.title'))",
                "call setbufline(gt#ui#GetState().typing_buf, 1, ['A CHRISTMAS CAROL', '', 'IN PR'])",
                'GT stop',
                # Plain :GT carries on without asking; :GT start asks, and
                # batch mode takes its default answer (continue).
                *[line for command in ['GT', 'GT start 46'] for line in [
                    command, 'sleep 50m',
                    "call assert_equal(['IN PR'], getbufline(gt#ui#GetState().typing_buf, 1, '$'))",
                    'GT stop']],
            ], env, vim)

    def test_plain_keys_are_accepted_for_typographic_characters(self):
        source = '“Yes”—café’s'
        for typed, correct in [('"Yes"-cafe\'s', 12), (source, 12), ('"Yes"-cafe`s', 11), ("'Yes'_cafe's", 9)]:
            with self.subTest(typed=typed), tempfile.TemporaryDirectory() as name:
                self.run_vim(Path(name), [
                    f'call gt#engine#Start(1, {json.dumps(source, ensure_ascii=False)}, 0)',
                    f'call setbufline(gt#ui#GetState().typing_buf, 1, {json.dumps(typed, ensure_ascii=False)})',
                    'call gt#engine#OnTextChanged()',
                    f'call assert_equal({correct}, gt#engine#GetState().stats.rel_correct)',
                ])


if __name__ == '__main__':
    unittest.main()
