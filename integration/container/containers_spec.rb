# frozen_string_literal: true

require 'support'

describe 'Container::Containers (real daemon)' do
  describe 'run / find' do
    it 'creates (pulling the image) and starts the container' do
      id = start_container
      info = containers.find(id)

      assert info.running?
      assert_equal id, info.id
    end

    it 'finds a container by name too' do
      name = unique(:containers)
      start_container(name: name)

      assert_equal name, containers.find(name).name
    end

    it 'returns nil for a container that does not exist' do
      assert_nil containers.find('mkit-it-nope')
    end

    it 'fails with the pull error when the image does not exist' do
      assert_raises(MKIt::Container::Error) { start_container(image: 'mkit-it/does-not-exist:1', command: 'true') }
    end

    it 'passes the environment' do
      env = [Integration::FakeEnv.new(MKIt::CType::ENVIRONMENT.to_s, 'GREETING', 'ola')]
      id = start_container(env: env)

      assert_includes containers.exec(id, 'env'), 'GREETING=ola'
    end

    it 'keeps the data of a named volume across containers' do
      binds = [Integration::FakeVolume.new(unique(:volumes), '/data')]
      first = start_container(binds: binds)
      containers.exec(first, "sh -c 'echo kept > /data/f'")
      containers.remove(first)

      assert_includes containers.exec(start_container(binds: binds), 'cat /data/f'), 'kept'
    end
  end

  describe 'stop / start / remove' do
    it 'stops the container and reports its exit code' do
      id = start_container
      containers.stop(id)
      info = containers.find(id)

      refute info.running?
      assert_equal 3, info.exit_code
    end

    it 'starts a stopped container again' do
      id = start_container
      containers.stop(id)
      containers.start(id)

      assert containers.find(id).running?
    end

    it 'removes a running container' do
      id = start_container
      containers.remove(id)

      assert_nil containers.find(id)
    end

    it 'does not fail to stop or remove a container that does not exist' do
      containers.stop('mkit-it-nope')
      containers.remove('mkit-it-nope')
    end

    it 'reports a container that exited by itself' do
      id = start_container(command: 'sh -c "exit 7"')
      info = eventually(message: 'the container did not exit') { containers.find(id).then { |i| i unless i.running? } }

      assert_equal 7, info.exit_code
    end
  end

  describe 'exec' do
    it 'returns the output of the command' do
      assert_includes containers.exec(start_container, 'echo ola'), 'ola'
    end

    it 'raises ExecFailed when the command fails' do
      assert_raises(MKIt::Container::ExecFailed) { containers.exec(start_container, 'false') }
    end

    it 'raises NotFound for a container that does not exist' do
      assert_raises(MKIt::Container::NotFound) { containers.exec('mkit-it-nope', 'true') }
    end
  end

  describe 'logs' do
    it 'returns the last lines of the output' do
      id = start_container(command: %q(sh -c 'echo one; echo two; sleep 60'))
      eventually { containers.logs(id, tail: 5).include?('two') }

      assert_includes containers.logs(id, tail: 1), 'two'
      refute_includes containers.logs(id, tail: 1), 'one'
    end

    it 'has the log file of the json-file driver, and none for a driver that has no file (Podman: journald)' do
      path = containers.log_path(start_container)

      if Integration.runtime == 'podman'
        assert_nil path
      else
        assert_match(%r{/containers/.+-json\.log\z}, path)
      end
    end

    it 'streams the output until the container ends' do
      id = start_container(command: %q(sh -c 'echo first; sleep 1; echo second'))
      text = +''
      containers.follow_logs(id, follow: true) { |chunk| text << chunk }

      assert_includes text, 'first'
      assert_includes text, 'second'
    end
  end

  describe 'attach_exec' do
    it 'gives a bidirectional io to an interactive command' do
      io = containers.attach_exec(start_container, ['sh'])
      io.write("echo attached-ok\nexit\n")
      output = Timeout.timeout(10) { io.read }
      io.close

      assert_includes output, 'attached-ok'
    end

    # a script has no terminal: the stdout and the stderr come apart, the input ends when the client closes its side, and
    # the exit code of the command is known
    it 'without a tty has the stdout and the stderr apart, and the exit code' do
      io = containers.attach_exec(start_container, ['sh', '-c', 'echo to-out; echo to-err >&2; exit 3'], tty: false)
      streams = Hash.new { |h, k| h[k] = +'' }
      demux = MKIt::Container::Docker::StreamDemux.new
      Timeout.timeout(10) do
        loop { demux.feed(io.readpartial(4096)) { |text, stream| streams[stream] << text } }
      rescue EOFError
        nil
      end

      assert_equal "to-out\n", streams[:stdout]
      assert_equal "to-err\n", streams[:stderr]
      assert_equal 3, io.exit_code
      io.close
    end

    it 'ends a command that reads its input when the input is closed' do
      io = containers.attach_exec(start_container, ['cat'], tty: false)
      io.write("hello\n")
      io.close_write
      streams = +''
      demux = MKIt::Container::Docker::StreamDemux.new
      Timeout.timeout(10) do
        loop { demux.feed(io.readpartial(4096)) { |text, _| streams << text } }
      rescue EOFError
        nil
      end

      assert_equal "hello\n", streams
      assert_equal 0, io.exit_code
      io.close
    end
  end
end
