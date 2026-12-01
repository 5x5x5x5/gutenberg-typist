" :GT publish — POST an export bundle to a typist guild board. The board's
" /account page issues the token.

function! gt#hub#Publish() abort
  let l:url = substitute(get(g:, 'gt_hub_url', ''), '/\+$', '', '')
  let l:token = get(g:, 'gt_hub_token', '')
  if l:url ==# '' || l:token ==# ''
    echohl WarningMsg | echomsg 'GT: Set g:gt_hub_url and g:gt_hub_token first' | echohl None
    return
  endif
  let l:tmp = tempname() . '.json'
  let l:res = gt#storage#ExportBundle(l:tmp)
  if !l:res.ok
    echohl WarningMsg | echomsg 'GT: ' . l:res.msg | echohl None
    return
  endif
  echomsg 'GT: Publishing to ' . l:url . ' ...'
  call gt#util#Curl(['-H', 'Authorization: Bearer ' . l:token,
        \ '-H', 'Content-Type: application/json', '--data-binary', '@' . l:tmp,
        \ l:url . '/api/v1/upload'], function('s:OnPublished', [l:tmp]))
endfunction

function! s:OnPublished(tmp, body, err) abort
  call delete(a:tmp)
  let l:err = a:err
  if l:err is v:null
    try
      let l:data = json_decode(a:body)
      let l:err = type(l:data) != v:t_dict ? 'unexpected response' : get(l:data, 'error', v:null)
    catch
      let l:err = 'unexpected response'
    endtry
  endif
  if l:err isnot v:null
    echohl ErrorMsg | echomsg 'GT: Publish failed: ' . l:err | echohl None
    return
  endif
  echomsg printf('GT: Published %d new session(s)', get(l:data, 'new_sessions', 0))
endfunction
