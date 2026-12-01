let s:idle = {'active': v:false, 'finalizing': v:false}
let s:state = copy(s:idle)

" Plain keys accepted for characters that otherwise need a digraph.
let s:fancy = '‘’‚‛“”„—–‐‑−àáâãäåçèéêëìíîïñòóôõöùúûüýÿÀÁÂÃÄÅÇÈÉÊËÌÍÎÏÑÒÓÔÕÖÙÚÛÜÝ'
let s:plain = "''''\"\"\"-----aaaaaaceeeeiiiinooooouuuuyyAAAAAACEEEEIIIINOOOOOUUUUY"

function! gt#engine#IsActive() abort
  return s:state.active
endfunction

function! gt#engine#GetState() abort
  return s:state
endfunction

function! s:CommonPrefix(old, new, old_len, new_len) abort
  if strpart(a:new, 0, strlen(a:old)) ==# a:old
    return a:old_len
  elseif strpart(a:old, 0, strlen(a:new)) ==# a:new
    return a:new_len
  endif
  let l:lo = 0
  let l:hi = min([a:old_len, a:new_len])
  while l:lo < l:hi
    let l:mid = float2nr(ceil((l:lo + l:hi) / 2.0))
    if strcharpart(a:old, 0, l:mid) ==# strcharpart(a:new, 0, l:mid)
      let l:lo = l:mid
    else
      let l:hi = l:mid - 1
    endif
  endwhile
  return l:lo
endfunction

function! gt#engine#Start(book_id, source_text, resume_offset) abort
  if s:state.active
    call gt#engine#Stop()
  endif

  let l:source_lines = gt#util#SplitLines(a:source_text)
  let l:line_offsets = [0]
  for l:line in l:source_lines
    call add(l:line_offsets, l:line_offsets[-1] + strchars(l:line) + 1)
  endfor

  " The typing buffer holds only this session's text, so per-keystroke work
  " does not grow with the position in the book. It starts at the source
  " line containing the resume point ("origin", a character offset), with
  " the already-typed part of that line pre-filled from the source.
  let l:done = strpart(a:source_text, 0, a:resume_offset)
  let l:partial = strpart(l:done, strridx(l:done, "\n") + 1)
  let l:partial_chars = split(l:partial, '\zs')

  let s:state = {
        \ 'active': v:true,
        \ 'finalizing': v:false,
        \ 'book_id': a:book_id,
        \ 'source_text': a:source_text,
        \ 'source_lines': l:source_lines,
        \ 'line_offsets': l:line_offsets,
        \ 'origin': strchars(l:done) - len(l:partial_chars),
        \ 'source_tail': split(strpart(a:source_text, strlen(l:done) - strlen(l:partial)), '\zs'),
        \ 'stats': gt#stats#New(),
        \ 'prev_typed_len': 0,
        \ 'typed_text': l:partial,
        \ 'typed_chars': l:partial_chars,
        \ 'correct_by_pos': repeat([1], len(l:partial_chars)),
        \ 'checkpoint_timer': v:null,
        \ 'dirty': v:false,
        \ 'last_changedtick': -1,
        \ 'session_uuid': gt#util#Uuid4(),
        \ 'session_date': strftime('%Y-%m-%d'),
        \}
  let s:state.stats.resume_base = strchars(l:done)

  call gt#ui#Open(l:source_lines)
  let l:ui = gt#ui#GetState()

  if l:partial !=# ''
    call setbufline(l:ui.typing_buf, 1, l:partial)
    call win_execute(l:ui.typing_win, 'call cursor(1, ' . (strlen(l:partial) + 1) . ')')
  endif
  let s:state.last_changedtick = getbufvar(l:ui.typing_buf, 'changedtick')
  call s:Render()
  startinsert!

  " Register autocmds
  augroup GTEngine
    autocmd!
  augroup END
  execute 'autocmd GTEngine TextChangedI,TextChanged <buffer=' . l:ui.typing_buf . '> call gt#engine#OnTextChanged()'
  execute 'autocmd GTEngine BufWinLeave <buffer=' . l:ui.typing_buf . '> call s:OnBufLeave()'
  execute 'autocmd GTEngine BufWinLeave <buffer=' . l:ui.source_buf . '> call s:OnBufLeave()'
  autocmd GTEngine TabLeave * call gt#engine#Stop()
  autocmd GTEngine VimLeavePre * call gt#engine#Stop()

  " Periodic checkpoint avoids one timer reset per keystroke.
  let s:state.checkpoint_timer = timer_start(max([gt#config#Get().save_interval_ms, 1]),
        \ function('s:Checkpoint'), {'repeat': -1})
endfunction

function! s:OnBufLeave() abort
  if s:state.active
    " Snapshot is maintained by TextChanged; defer window cleanup until Vim
    " has completed the close that triggered BufWinLeave.
    call gt#engine#OnTextChanged()
    let l:id = s:state.session_uuid
    call timer_start(0, {-> s:StopIfCurrent(l:id)})
  endif
endfunction

function! s:StopIfCurrent(id) abort
  if s:state.active && s:state.session_uuid ==# a:id
    call gt#engine#Stop()
  endif
endfunction

function! gt#engine#OnTextChanged() abort
  let l:ui = gt#ui#GetState()
  if !s:state.active || !bufexists(l:ui.typing_buf)
    return
  endif
  let l:changedtick = getbufvar(l:ui.typing_buf, 'changedtick')
  if l:changedtick == s:state.last_changedtick
    return
  endif
  let s:state.last_changedtick = l:changedtick
  let s:state.dirty = v:true

  let l:typed_text = gt#util#FlattenLines(getbufline(l:ui.typing_buf, 1, '$'))
  let l:typed_chars = split(l:typed_text, '\zs')
  let l:typed_len = len(l:typed_chars)
  let l:origin = s:state.origin

  " Compare only the changed suffix. Arbitrary edits are handled by finding
  " the longest unchanged prefix against the previous transcript.
  let l:common = s:CommonPrefix(s:state.typed_text, l:typed_text,
        \ len(s:state.typed_chars), l:typed_len)
  let l:correct_by_pos = l:common > 0 ? s:state.correct_by_pos[: l:common - 1] : []
  for l:i in range(l:common, l:typed_len - 1)
    let l:want = get(s:state.source_tail, l:i, '')
    let l:ok = l:typed_chars[l:i] ==# l:want || l:typed_chars[l:i] ==# tr(l:want, s:fancy, s:plain)
    call add(l:correct_by_pos, l:ok)
    if !l:ok
      " Keyed by 1-based position in the whole book.
      let s:state.stats.ever_wrong[l:origin + l:i + 1] = 1
    endif
  endfor
  let s:state.typed_chars = l:typed_chars
  let s:state.typed_text = l:typed_text
  let s:state.correct_by_pos = l:correct_by_pos

  " Update stats with session-relative counts: the pre-filled part of the
  " resume line comes from the source (so it always matches) and must not
  " count as typed or correct — it would inflate lifetime chars and produce
  " fluke best_wpm values that max-merge never forgets.
  let l:base = s:state.stats.resume_base - l:origin
  let l:rel_typed = max([l:typed_len - l:base, 0])
  let l:rel_correct = count(l:correct_by_pos[l:base :], 1)
  let s:state.stats.corrections = 0
  for l:pos in keys(s:state.stats.ever_wrong)
    let l:index = str2nr(l:pos) - 1 - l:origin
    if l:index >= l:base && l:index < l:typed_len && l:correct_by_pos[l:index]
      let s:state.stats.corrections += 1
    endif
  endfor
  call gt#stats#UpdateFromComparison(s:state.stats, l:rel_typed, l:rel_correct,
        \ s:state.prev_typed_len, reltimefloat(reltime()))
  let s:state.prev_typed_len = l:rel_typed

  call s:Render()
endfunction

" Scroll the source pane to the next character, highlight its visible lines
" and refresh the statusline.
function! s:Render() abort
  let l:origin = s:state.origin
  let l:offsets = s:state.line_offsets
  let l:source_len = l:offsets[-1] - 1
  " Book position (in characters) of the next character to type.
  let l:typed_len = min([l:origin + len(s:state.typed_chars), l:source_len])

  " Sync source scroll first so highlights apply to the post-scroll
  " visible range (avoids a one-frame unhighlighted blip on scroll).
  let [l:lo, l:hi] = [0, len(s:state.source_lines) - 1]
  while l:lo < l:hi
    let l:mid = (l:lo + l:hi + 1) / 2
    if l:offsets[l:mid] <= l:typed_len
      let l:lo = l:mid
    else
      let l:hi = l:mid - 1
    endif
  endwhile
  call gt#ui#SyncSourceScroll(l:lo)

  " Text before the origin was typed in earlier sessions: shown as correct.
  let [l:top, l:bot] = gt#ui#GetVisibleRange()
  let l:matches = {}
  let l:last = min([l:offsets[l:bot + 1], l:typed_len])
  if l:last > l:offsets[l:top]
    for l:pos in range(l:offsets[l:top] + 1, l:last)
      let l:matches[l:pos] = l:pos <= l:origin || s:state.correct_by_pos[l:pos - l:origin - 1]
    endfor
  endif
  call gt#highlight#Apply(gt#ui#GetState().source_buf, s:state.source_lines,
        \ l:typed_len, l:matches, l:top, l:bot)

  call gt#ui#UpdateStatsDisplay(gt#stats#Wpm(s:state.stats), gt#stats#Accuracy(s:state.stats),
        \ l:source_len > 0 ? (l:typed_len * 100.0) / l:source_len : 0.0)
endfunction

function! s:Checkpoint(_timer) abort
  if s:state.active && s:state.dirty
    if s:SaveSession()
      let s:state.dirty = v:false
    else
      echomsg 'GT: Could not save progress checkpoint'
    endif
  endif
endfunction

" The saved offset is a byte offset into the book text.
function! s:SaveSession() abort
  return gt#storage#SaveSession(s:state.book_id, {
        \ 'book_id': s:state.book_id,
        \ 'offset': strlen(strcharpart(s:state.source_text, 0,
        \     s:state.origin + len(s:state.typed_chars))),
        \ 'total_chars_typed': s:state.stats.total_chars_typed,
        \ 'correct_chars': s:state.stats.correct_chars,
        \})
endfunction

function! gt#engine#Stop() abort
  if !s:state.active || s:state.finalizing
    return
  endif
  call gt#engine#OnTextChanged()
  let s:state.finalizing = v:true
  let s:state.active = v:false

  " Save session before cleanup
  let l:progress_saved = s:SaveSession()

  " Build a SPEC.md schema-1 session record from the final transcript.
  let l:elapsed = 0.0
  if s:state.stats.start_time isnot v:null
    let l:elapsed = reltimefloat(reltime()) - s:state.stats.start_time
  endif
  let l:chars = s:state.stats.rel_typed
  let l:errors = s:state.stats.rel_typed - s:state.stats.rel_correct
  if l:errors < 0
    let l:errors = 0
  endif
  let l:base = s:state.stats.resume_base
  let l:corrections = get(s:state.stats, 'corrections', 0)
  let l:wall_ms = float2nr(round(l:elapsed * 1000))
  " Per-event rounding can nudge active a few ms past wall; never let a
  " legitimate session trip the active<=wall plausibility flag.
  let l:active_ms = min([s:state.stats.active_ms, l:wall_ms])

  let l:prev_best = get(gt#storage#LoadLifetimeStats(), 'best_wpm', 0)
  let l:msg = 'GT: Session saved'
  if l:chars > 0
    let l:book = {'gutenberg_id': str2nr(s:state.book_id)}
    let l:meta = gt#storage#LoadBookMetadata(s:state.book_id)
    if l:meta isnot v:null && get(l:meta, 'title', '') !=# ''
      let l:book.title = l:meta.title
    endif
    let l:record_saved = gt#storage#AppendSessionRecord({
          \ 'id': s:state.session_uuid,
          \ 'machine': gt#storage#MachineId(),
          \ 'date': s:state.session_date,
          \ 'book': l:book,
          \ 'range': {'start': l:base, 'end': l:base + l:chars},
          \ 'active_ms': l:active_ms,
          \ 'wall_ms': l:wall_ms,
          \ 'chars_typed': l:chars,
          \ 'errors_uncorrected': l:errors,
          \ 'corrections': l:corrections,
          \})

    if !l:record_saved
      let l:msg = 'GT: Could not save session record'
    endif
    " One-line recap on SPEC §5.3 numbers: gross WPM over active time,
    " accuracy = (chars - errors) / (chars + corrections).
    if l:record_saved && l:active_ms > 0
      let l:wpm = (l:chars / 5.0) / (l:active_ms / 60000.0)
      let l:msg = printf('GT: Session saved — %.0f wpm · %.1f%% accuracy · %d chars · %s',
            \ l:wpm,
            \ ((l:chars - l:errors) * 100.0) / (l:chars + l:corrections),
            \ l:chars,
            \ l:elapsed >= 60.0
            \   ? float2nr(round(l:elapsed / 60.0)) . ' min'
            \   : float2nr(round(l:elapsed)) . ' sec')
      if l:active_ms >= 10000 && float2nr(round(l:wpm)) > l:prev_best
        let l:msg .= ' · new best WPM!'
      endif
    endif
  endif
  if !l:progress_saved
    let l:msg = 'GT: Could not save progress checkpoint'
  endif

  " Clear autocmds
  augroup GTEngine
    autocmd!
  augroup END

  " Stop periodic checkpoints
  if s:state.checkpoint_timer isnot v:null
    call timer_stop(s:state.checkpoint_timer)
  endif

  " Clear highlights
  let l:ui = gt#ui#GetState()
  if l:ui.source_buf != -1 && bufexists(l:ui.source_buf)
    call gt#highlight#Clear(l:ui.source_buf)
  endif

  " Close UI
  stopinsert
  call gt#ui#Close()

  let s:state = copy(s:idle)

  echomsg l:msg
endfunction
