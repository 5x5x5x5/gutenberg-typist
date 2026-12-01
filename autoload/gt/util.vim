function! gt#util#SplitLines(str) abort
  return split(a:str, "\n", 1)
endfunction

function! gt#util#FlattenLines(lines) abort
  return join(a:lines, "\n")
endfunction

" Async curl. Callback(body, err) fires exactly once, after the process has
" exited and its output is drained; err is v:null on success, otherwise
" curl's own message. --fail turns HTTP 4xx/5xx into a nonzero exit.
function! gt#util#Curl(args, Callback) abort
  let l:ctx = {'out': '', 'err': '', 'Callback': a:Callback, 'done': 0, 'closed': 0, 'status': v:null}

  function! l:ctx.on_out(_ch, msg) abort
    let self.out .= a:msg
  endfunction

  function! l:ctx.on_err(_ch, msg) abort
    let self.err .= a:msg
  endfunction

  function! l:ctx.on_close(_ch) abort
    let self.closed = 1
    call self.finish()
  endfunction

  function! l:ctx.on_exit(_job, code) abort
    let self.status = a:code
    call self.finish()
  endfunction

  function! l:ctx.finish() abort
    if self.done || !self.closed || self.status is v:null
      return
    endif
    let self.done = 1
    let l:Cb = self.Callback
    let l:out = self.out
    let l:err = trim(self.err)
    if self.status == 0
      call timer_start(0, {-> l:Cb(l:out, v:null)})
    else
      let l:msg = l:err !=# '' ? l:err : 'curl failed (exit ' . self.status . ')'
      call timer_start(0, {-> l:Cb(v:null, l:msg)})
    endif
  endfunction

  try
    let l:job = job_start(['curl', '-sSL', '--fail', '--max-time', '30'] + a:args, {
          \ 'out_cb': l:ctx.on_out,
          \ 'err_cb': l:ctx.on_err,
          \ 'close_cb': l:ctx.on_close,
          \ 'exit_cb': l:ctx.on_exit,
          \ 'out_mode': 'raw',
          \ 'err_mode': 'raw',
          \})
    if job_status(l:job) !=# 'fail'
      return
    endif
  catch
  endtry
  let l:ctx.status = 127
  let l:ctx.closed = 1
  call l:ctx.finish()
endfunction

function! gt#util#UriEncode(str) abort
  " URLs percent-encode UTF-8 bytes, not Unicode code points.
  let l:encoded = ''
  for l:i in range(strlen(a:str))
    let l:byte = strpart(a:str, l:i, 1)
    let l:encoded .= l:byte =~# '^[A-Za-z0-9_.~-]$'
          \ ? l:byte : printf('%%%02X', char2nr(l:byte))
  endfor
  return l:encoded
endfunction

" Session identity (SPEC.md schema 1). Seeded once per Vim instance.
let s:uuid_seed = srand()

function! gt#util#Uuid4() abort
  let l:h = '0123456789abcdef'
  let l:s = ''
  for l:i in range(36)
    if index([8, 13, 18, 23], l:i) >= 0
      let l:s .= '-'
    elseif l:i == 14
      let l:s .= '4'
    elseif l:i == 19
      let l:s .= l:h[8 + rand(s:uuid_seed) % 4]
    else
      let l:s .= l:h[rand(s:uuid_seed) % 16]
    endif
  endfor
  return l:s
endfunction

" Deterministic legacy-record id per SPEC.md §9: SHA-256 of
" namespace + NL + machine + NL + "legacy-v0", sliced into UUID shape
" with forced version/variant nibbles. Same machine -> same id, always.
function! gt#util#LegacyUuid(machine) abort
  let l:d = sha256("8c8f6a1e-2b7d-4f5a-9c3e-747970697374\n"
        \ . a:machine . "\nlegacy-v0")
  let l:v = printf('%x', or(and(str2nr(l:d[16], 16), 3), 8))
  return l:d[0:7] . '-' . l:d[8:11] . '-8' . l:d[13:15] . '-'
        \ . l:v . l:d[17:19] . '-' . l:d[20:31]
endfunction
