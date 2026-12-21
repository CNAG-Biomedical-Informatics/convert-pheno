import {useEffect, useState} from 'react'
import {mappingDigest} from './desktop'
import {applyReviewChange, type ReviewChange} from './reviewEdits'
import type {Draft, FileHandle, Job} from './types'

type Session = {
  id: string
  original: string
  handle: FileHandle
  draft: Draft
  epoch: number
  changes: ReviewChange[]
}

export type RunReview = {
  original: string
  changes: ReviewChange[]
  apply: (change:ReviewChange)=>void
  remove: (index:number)=>void
  rerun: ()=>void
  openMapping: (column:string)=>void
  busy: boolean
}

// Keep at most one editable run, bound to the active project's input selection.
// The mapping itself lives in the normal editor, so saving the project also
// preserves corrections. Other runs remain available for read-only inspection.
export function useRunReview(
  job: Job | undefined, draft: Draft, epoch: React.RefObject<number>,
  update: (text:string,restore?:FileHandle)=>void,
) {
  const [session,setSession] = useState<Session>()
  const [verified,setVerified] = useState<string>()
  const start = (id: string | undefined, original: string, settings: Draft, handle?:FileHandle) => {
    setSession(id && original && handle ? {id,original,handle,draft:settings,epoch:epoch.current,changes:[]} : undefined)
    setVerified(undefined)
  }
  const current = session && session.id===job?.id && session.epoch===epoch.current &&
    job.conversion===draft.conversion && session.draft===draft ? session : undefined
  const fingerprint = current && job?.fingerprints?.find(item=>item.role==='mapping')?.sha256
  const original = current?.original
  const id = current?.id
  useEffect(()=>{
    if (session && session.epoch!==epoch.current) setSession(undefined)
  })
  useEffect(()=>{
    if (!id || !original || !fingerprint) return
    let active = true
    void mappingDigest(original).then(hash=>{
      if (active) setVerified(hash===fingerprint ? id : undefined)
    }).catch(()=>{if (active) setVerified(undefined)})
    return ()=>{active=false}
  },[id,original,fingerprint])

  function edit(changes: ReviewChange[], text: string) {
    if (!current || current.epoch!==epoch.current) throw new Error('The mapping changed. Reopen the run before editing.')
    update(text,changes.length ? undefined : current.handle)
    setSession({...current,epoch:epoch.current,changes})
  }
  const review = current && verified===id && fingerprint ? {
    original:current.original, changes:current.changes,
    apply:(change:ReviewChange, text:string)=>edit([...current.changes,change],applyReviewChange(text,change)),
    remove:(index:number)=>{
      const changes = current.changes.filter((_,i)=>i!==index)
      edit(changes,changes.reduce(applyReviewChange,current.original))
    },
  } : undefined
  return {start,review}
}
