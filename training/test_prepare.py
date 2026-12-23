"""What prepare.py does with texts. `uvx --with numpy pytest`, needs nothing else."""

import pytest

from prepare import read_metadata, stop_if_changed
from tts.text import Tokenizer, read_dictionary, split


@pytest.fixture
def recordings(tmp_path):
    (tmp_path / "a.wav").touch()
    (tmp_path / "b").mkdir()
    (tmp_path / "b" / "c.wav").touch()
    return tmp_path


def names(tokenizer, text):
    of = {i: name for name, i in tokenizer.id.items()}
    return " ".join(of[i] for i in tokenizer.encode(text))


def test_metadata(recordings):
    (recordings / "metadata.csv").write_text("File|Text|Session\na.wav|Hello.|May 3\n\nb/c.wav| Good evening. \n")
    assert read_metadata(recordings) == {"May_3": [("a.wav", "Hello.")], "b": [("b/c.wav", "Good evening.")]}


@pytest.mark.parametrize(
    "line, mistake", [("a.wav;Hello.", "no |"), ("a.wav|", "no text"), ("d.wav|Hello.", "no file")]
)
def test_mistakes_in_metadata(recordings, line, mistake):
    (recordings / "metadata.csv").write_text(f"file|text\na.wav|Hello.\n{line}\n")
    with pytest.raises(SystemExit, match=f"line 3: there is {mistake}".replace("|", r"\|")):
        read_metadata(recordings)


def test_changed_texts(tmp_path):
    stop_if_changed(tmp_path, "en-US", {"May": ["Hello."]})
    stop_if_changed(tmp_path, "en-US", {"May": ["Hello."]})
    with pytest.raises(SystemExit):
        stop_if_changed(tmp_path, "en-US", {"May": ["Hello!"]})


def test_split():
    assert split("“Well,” he said… ‘It’s 3.50!’") == ["well", ",", "he", "said", ",", "it's", "3", "50", "."]


def test_letters():
    tokenizer = Tokenizer.of("en-US", ["A quick brown fox jumps over the lazy dog."] * 300 + ["Café."])
    assert "é" not in tokenizer.letters  # once is not enough to learn it
    assert names(tokenizer, "Café, Œuvre") == "^ c a f e , o e u v r e ."
    assert tokenizer.fits("Café") and not tokenizer.fits("天") and not tokenizer.fits("7") and not tokenizer.fits("...")


def test_dictionary(tmp_path):
    (tmp_path / "dictionary.txt").write_text("read R EH1 D # past\nread(2) R IY1 D\nyacht Y AA1 T\n")
    words = read_dictionary(tmp_path / "dictionary.txt")
    assert words["read"] == [["R", "EH1", "D"], ["R", "IY1", "D"]]
    seldom, often = (Tokenizer.of("en-US", ["It's yours. Read a yacht."] * n, words) for n in (5, 50))
    assert names(seldom, "Read a yacht's") == "^ /R /EH1 /D _ a _ /Y /AA1 /T ' s ."
    assert names(often, "Read a yacht's") == "^ r e a d _ a _ /Y /AA1 /T ' s ."


def test_start_from_a_voice():
    old = Tokenizer("en-US", ["a", "b"], ["AA1", "Y"], {"yacht": ["Y", "AA1"]})
    new = Tokenizer.of("en-US", ["Öab"] * 10, {"öl": [["UE", "L"]], "ab": [["A"], ["B"]]}, old)
    assert new.letters == ["a", "b", "ö"] and new.sounds == ["AA1", "Y", "L", "UE"]
    assert new.words == {"yacht": ["Y", "AA1"], "öl": ["UE", "L"]}  # the old voice had a reason to leave out "ab"
    german = Tokenizer.of("de-DE", ["Öab"] * 10, start=old)
    assert german.letters == ["a", "b", "ö"] and not german.words
