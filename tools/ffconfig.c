// Interrogates a BUILT FFmpeg through its own API, so every claim this repo publishes is
// verified against the linked library rather than against the script that produced it.
//
// That distinction is the whole point. A licence tier lives in the configure string, not in a
// filename and not in a build recipe: an FFmpeg configured --enable-gpl relicenses whatever links
// it, whether or not a GPL codec is ever called. So the tier is checked by asking libavutil.
//
// Consumers can compile this against a downloaded archive to re-verify it themselves; lain's
// cmake/addffmpeg.cmake does exactly that at configure time.
//
//   ffconfig config              print the configure string
//   ffconfig license             print the licence name
//   ffconfig has-encoder NAME    exit 0 if present, 1 if not
//   ffconfig has-decoder NAME    exit 0 if present, 1 if not
//   ffconfig inventory           list encoders, decoders, muxers and demuxers

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>

#include <stdio.h>
#include <string.h>

static void inventory(void)
{
	void* it = NULL;
	const AVCodec* codec = NULL;

	printf("[encoders]\n");
	while ((codec = av_codec_iterate(&it)))
	{
		if (av_codec_is_encoder(codec))
			printf("%s\n", codec->name);
	}

	it = NULL;
	printf("\n[decoders]\n");
	while ((codec = av_codec_iterate(&it)))
	{
		if (av_codec_is_decoder(codec))
			printf("%s\n", codec->name);
	}

	it = NULL;
	const AVOutputFormat* muxer = NULL;
	printf("\n[muxers]\n");
	while ((muxer = av_muxer_iterate(&it)))
		printf("%s\n", muxer->name);

	it = NULL;
	const AVInputFormat* demuxer = NULL;
	printf("\n[demuxers]\n");
	while ((demuxer = av_demuxer_iterate(&it)))
		printf("%s\n", demuxer->name);
}

int main(int argc, char** argv)
{
	if (argc < 2)
	{
		fprintf(stderr, "usage: ffconfig config|license|inventory|has-encoder NAME|has-decoder NAME\n");
		return 2;
	}

	if (strcmp(argv[1], "config") == 0)
	{
		printf("%s\n", avutil_configuration());
		return 0;
	}
	if (strcmp(argv[1], "license") == 0)
	{
		printf("%s\n", avutil_license());
		return 0;
	}
	if (strcmp(argv[1], "inventory") == 0)
	{
		inventory();
		return 0;
	}
	if (argc == 3 && strcmp(argv[1], "has-encoder") == 0)
		return avcodec_find_encoder_by_name(argv[2]) != NULL ? 0 : 1;
	if (argc == 3 && strcmp(argv[1], "has-decoder") == 0)
		return avcodec_find_decoder_by_name(argv[2]) != NULL ? 0 : 1;

	fprintf(stderr, "unknown query: %s\n", argv[1]);
	return 2;
}
