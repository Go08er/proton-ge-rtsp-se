#!/usr/bin/env python3
"""Execute extracted P15 vs 0061 timestamp boundary code, never compile Wine.

The COM/Unix boundary is stubbed. Read/error checks, buffer_unlock's legacy
selection and the MF packet assignments are actual source, not a model fix.
The separate public-MFT control tests the real decoder with identical bytes.
"""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = None
CC = "cc"
PATCH = ROOT / "patches/proposed/0061-winedmo-preserve-demuxed-video-timestamps.patch"


def function(text, signature):
    start = text.index(signature)
    brace = text.index("{", start)
    depth = 1
    end = brace + 1
    while depth:
        depth += (text[end] == "{") - (text[end] == "}")
        end += 1
    return text[start:end]


STUBS = r'''
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
typedef int NTSTATUS, HRESULT;
typedef unsigned UINT, DWORD;
typedef int64_t INT64;
typedef unsigned char BYTE;
typedef uintptr_t UINT_PTR;
typedef struct { unsigned capacity, length; BYTE data[128]; } Buffer;
typedef struct { Buffer *pBuffer; unsigned dwStatus; INT64 rtTimestamp, rtTimelength; } DMO_OUTPUT_DATA_BUFFER;
typedef void IMFSample;
struct winedmo_demuxer { uint64_t handle; };
struct sample { UINT_PTR data; unsigned size, flags; INT64 pts, dts, duration; };
struct demuxer_read_params { struct winedmo_demuxer demuxer; struct sample sample; UINT stream; };
static struct sample input;
static NTSTATUS result;
#define CDECL
#define TRACE(...) ((void)0)
#define WARN(...) ((void)0)
#define ERR(...) ((void)0)
#define FAILED(x) ((x)<0)
#define SUCCEEDED(x) ((x)>=0)
#define STATUS_BUFFER_TOO_SMALL -2
#define STATUS_END_OF_FILE -3
#define SAMPLE_FLAG_SYNC_POINT 1
#define SAMPLE_FLAG_DISCONTINUITY 2
#define SAMPLE_FLAG_INCOMPLETE 4
#define DMO_OUTPUT_DATA_BUFFERF_TIME 1
#define DMO_OUTPUT_DATA_BUFFERF_TIMELENGTH 2
#define DMO_OUTPUT_DATA_BUFFERF_SYNCPOINT 4
#define DMO_OUTPUT_DATA_BUFFERF_DISCONTINUITY 8
#define DMO_OUTPUT_DATA_BUFFERF_INCOMPLETE 16
#define IMFSample_SetUINT64(...) ((void)0)
#define IMFSample_SetUINT32(...) ((void)0)
#define IMFSample_SetSampleTime(...) ((void)0)
#define IMFSample_SetSampleDuration(...) ((void)0)
#define IMFSample_Release(...) ((void)0)
#define IID_IMFSample 0
static HRESULT IMediaBuffer_GetMaxLength(Buffer *b, DWORD *n) { *n=b->capacity; return 0; }
static HRESULT IMediaBuffer_GetBufferAndLength(Buffer *b, BYTE **p, DWORD *n) { *p=b->data; *n=b->length; return 0; }
static HRESULT IMediaBuffer_SetLength(Buffer *b, DWORD n) { b->length=n; return 0; }
static HRESULT qi(Buffer *b, void **p) { (void)b; *p=NULL; return -1; }
#define IMediaBuffer_QueryInterface(b,i,p) qi(b,p)
static NTSTATUS unix_read(struct demuxer_read_params *p) { p->sample=input; p->stream=4; return result; }
#define UNIX_CALL(name,params) unix_read(params)
'''


def audit_metadata(wine):
    main=(wine/'dlls/winedmo/main.c').read_text()
    media=(wine/'dlls/winedmo/media_source.c').read_text()
    helper=function(main,'NTSTATUS winedmo_demuxer_read_timed(')
    for token in ('if (pts) *pts = INT64_MIN;', 'if (dts) *dts = INT64_MIN;',
                  'UNIX_CALL( demuxer_read, &params )',
                  'if (pts) *pts = params.sample.pts;', 'if (dts) *dts = params.sample.dts;'):
        assert token in helper, token
    assert helper.index('if (pts) *pts = params.sample.pts;') > helper.index('if (status)')
    wrapper=function(main,'NTSTATUS CDECL winedmo_demuxer_read(')
    assert 'winedmo_demuxer_read_timed( demuxer, stream, buffer, buffer_size, NULL, NULL )' in wrapper
    assert 'status = winedmo_demuxer_read_timed(source->demuxer' in media
    assert 'if (stream->is_video)\n            {\n                pkt->pts = packet_pts != INT64_MIN ? packet_pts : packet_dts;\n                pkt->dts = packet_dts;\n            }' in media


class MetadataTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="rtsp-timestamp-boundary-")
        cls.base = Path(cls.tmp.name)
        cls.patched = cls.base / "patched"
        for name in ("main.c", "media_source.c", "winedmo_private.h"):
            dest = cls.patched / "dlls/winedmo" / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(SOURCE / "dlls/winedmo" / name, dest)
        subprocess.run(["git", "apply", "--no-index", "--whitespace=error-all", str(PATCH)],
                       cwd=cls.patched, check=True, capture_output=True)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def compile_and_run(self, fixed):
        source = self.patched if fixed else SOURCE
        main = (source/"dlls/winedmo/main.c").read_text()
        media = (source/"dlls/winedmo/media_source.c").read_text()
        code = STUBS + function(main,"static void buffer_lock(") + "\n" + function(main,"static void buffer_unlock(")
        if fixed:
            code += "\n" + function(main,"NTSTATUS winedmo_demuxer_read_timed(")
        code += "\n" + function(main,"NTSTATUS CDECL winedmo_demuxer_read(")
        assignments = media[media.index("            pkt->dts      ="):media.index("            list_init(&pkt->entry);")]
        call = ("winedmo_demuxer_read_timed(demuxer,&index,&output,&bytes,&packet_pts,&packet_dts)" if fixed
                else "winedmo_demuxer_read(demuxer,&index,&output,&bytes)")
        code += r'''
static void check(INT64 pts, INT64 dts, int video, NTSTATUS error, unsigned size)
{
    Buffer buf={.capacity=64};
    DMO_OUTPUT_DATA_BUFFER output={.pBuffer=&buf}, legacy={.pBuffer=&buf};
    struct winedmo_demuxer demuxer={1};
    struct { INT64 pts,dts,duration; } packet, *pkt=&packet;
    struct { int is_video; } stream_value={video}, *stream=&stream_value;
    INT64 packet_pts=INT64_MIN, packet_dts=INT64_MIN;
    UINT index=0,bytes=0;
    input=(struct sample){.size=size,.pts=pts,.dts=dts,.duration=333333};
    result=error;
    NTSTATUS status=CALL;
    INT64 old=pts;
    if (dts!=INT64_MIN && (old==INT64_MIN || old>dts)) old=dts;
    assert(output.rtTimestamp==old);
    assert(bytes==size && index==4);
    if (error || size>64)
    {
        assert(status==(error ? error : STATUS_BUFFER_TOO_SMALL));
        assert(packet_pts==INT64_MIN && packet_dts==INT64_MIN);
        return;
    }
    assert(!status);
ASSIGNMENTS
    (void)stream; (void)packet_pts; (void)packet_dts;
    if (FIXED && video)
    { assert(pkt->pts==(pts!=INT64_MIN ? pts : dts)); assert(pkt->dts==dts); }
    else { assert(pkt->pts==old && pkt->dts==old); }
    assert(pkt->duration==333333);
    assert(!winedmo_demuxer_read(demuxer,&index,&legacy,&bytes));
    assert(legacy.rtTimestamp==output.rtTimestamp && legacy.dwStatus==output.dwStatus);
}
int main(void)
{
    const INT64 times[][2]={{100,30},{30,100},{0,-10},{INT64_MIN,30},{30,INT64_MIN},{INT64_MIN,INT64_MIN}};
    for (unsigned i=0;i<6;++i)
        for (int video=0;video<=1;++video)
        { check(times[i][0],times[i][1],video,0,32); check(times[i][0],times[i][1],video,0,100); }
    check(100,30,1,STATUS_BUFFER_TOO_SMALL,100);
    check(100,30,1,STATUS_END_OF_FILE,0);
    check(100,30,1,-99,0);
    puts(FIXED ? "fixed: exact video PTS/DTS; legacy/audio/errors unchanged" : "old: video PTS becomes DTS (negative reproduced)");
}
'''.replace("CALL",call).replace("ASSIGNMENTS",assignments).replace("FIXED",str(int(fixed)))
        path = self.base / ("fixed.c" if fixed else "old.c")
        path.write_text(code)
        binary = path.with_suffix("")
        subprocess.run([CC,"-std=c11","-Wall","-Wextra","-Werror","-O2",str(path),"-o",str(binary)],check=True)
        return subprocess.check_output([str(binary)],text=True)

    def test_old_fails_exact_video_timing(self):
        self.assertIn("negative reproduced",self.compile_and_run(False))

    def test_fix_preserves_both_times_without_changing_other_routes(self):
        audit_metadata(self.patched)
        self.assertIn("legacy/audio/errors unchanged",self.compile_and_run(True))

    def test_stale_or_mutated_timestamp_assignment_rejected(self):
        with self.assertRaises(ValueError):
            audit_metadata(SOURCE)
        file=self.patched/'dlls/winedmo/media_source.c'
        original=file.read_text()
        try:
            file.write_text(original.replace('pkt->dts = packet_dts;', 'pkt->dts = packet_pts;'))
            with self.assertRaises(AssertionError):
                audit_metadata(self.patched)
        finally:
            file.write_text(original)


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wine-tree",type=Path,required=True,help="unchanged P15 prepared Wine")
    parser.add_argument("--cc",default="cc")
    parser.add_argument("--audit-only",action="store_true",help="audit integrated source; no extraction or compilation")
    args=parser.parse_args()
    SOURCE=args.wine_tree.resolve(strict=True)
    CC=args.cc
    if args.audit_only:
        audit_metadata(SOURCE)
        print('PASS: separate compressed video PTS/DTS source contract')
        raise SystemExit(0)
    unittest.main(argv=[__file__],verbosity=2)
