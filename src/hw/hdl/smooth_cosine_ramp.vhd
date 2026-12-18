-------------------------------------------------------------------------------
-- Smooth cosine setpoint ramp
--
-- In smooth mode (mode = "00"), a change in new_setpt while IDLE starts
-- a ramp. The block captures cur_setpt as the starting value and latches
-- new_setpt and phase_inc for the duration of the ramp.
--
-- Each 10 kHz trigger advances the phase using the latched increment.
-- The CORDIC cosine supplies the weight (1 + cos(phase)) / 2. The
-- arithmetic pipeline scales the difference between the target and
-- starting setpoint by this weight and adds it to the starting setpoint.
-- rampout carries the resulting sample, and smooth_active marks the ramp.
--
-- After the phase crosses zero, the state machine returns to IDLE on a
-- subsequent 10 kHz trigger. The last output is a pipeline sample and can
-- differ from the exact target.
--
-- During the ramp, input changes do not affect the active profile. On
-- return to IDLE, the block can accept the latest new_setpt if it differs
-- from the previous target. When issuing a new target from the ARM, write
-- phase_inc first so the matching increment is available at acceptance.
-------------------------------------------------------------------------------



library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity smooth_cosine_ramp is
  port (
    clk           : in  std_logic;
    reset         : in  std_logic;
    enb           : in  std_logic;
    tenkhz_trig   : in  std_logic;
    mode          : in  std_logic_vector(1 downto 0);
    cur_setpt     : in  signed(19 downto 0);
    new_setpt     : in  signed(19 downto 0);
    phase_inc     : in  signed(31 downto 0);
    smooth_active : out std_logic;
    rampout       : out signed(19 downto 0)
  );
end entity;

architecture behv of smooth_cosine_ramp is
  component cordic_sine
    port (
      aclk                : in  std_logic;
      s_axis_phase_tvalid : in  std_logic;
      s_axis_phase_tdata  : in  std_logic_vector(23 downto 0);
      m_axis_dout_tvalid  : out std_logic;
      m_axis_dout_tdata   : out std_logic_vector(47 downto 0)
    );
  end component;

  type state_type is (IDLE, RUN_RAMP);
  signal state : state_type;

  constant NEG_PI : signed(31 downto 0) := to_signed(-421657300, 32);

  signal cordic_dout   : std_logic_vector(47 downto 0);
  signal phase         : signed(31 downto 0);
  signal phase_inc_lat : signed(31 downto 0);
  signal phase_out     : signed(23 downto 0);
  signal cos           : signed(23 downto 0);
  signal raised_cos    : signed(23 downto 0);
  signal rampout_wdiff : signed(47 downto 0);
  signal rampout_fp    : signed(23 downto 0);
  signal last_point    : std_logic;
  signal new_setpt_prev : signed(19 downto 0);
  signal new_setpt_lat  : signed(19 downto 0);
  signal old_setpt      : signed(19 downto 0);
begin
  uut: cordic_sine
    port map (
      aclk                => clk,
      s_axis_phase_tvalid => tenkhz_trig,
      s_axis_phase_tdata  => std_logic_vector(phase_out),
      m_axis_dout_tvalid  => open,
      m_axis_dout_tdata   => cordic_dout
    );

  cos <= signed(cordic_dout(23 downto 0));

  process (clk)
  begin
    if rising_edge(clk) then
      if reset = '1' or enb = '0' then
        state          <= IDLE;
        phase          <= NEG_PI;
        phase_inc_lat  <= (others => '0');
        phase_out      <= NEG_PI(31 downto 8);
        rampout_wdiff  <= (others => '0');
        rampout        <= (others => '0');
        raised_cos     <= (others => '0');
        rampout_fp     <= (others => '0');
        last_point     <= '0';
        smooth_active  <= '0';
        new_setpt_prev <= (others => '0');
      else
        case state is
          when IDLE =>
            -- Sample the requested target only in IDLE. The latest
            -- pending target is visible after the active ramp completes.
            new_setpt_prev <= new_setpt;
            last_point     <= '0';
            smooth_active  <= '0';
            phase          <= NEG_PI;
            raised_cos     <= (others => '0');
            rampout_wdiff  <= (others => '0');

            if new_setpt_prev /= new_setpt and mode = "00" then
              old_setpt     <= cur_setpt;
              new_setpt_lat <= new_setpt;
              phase_inc_lat <= phase_inc;
              phase_out     <= NEG_PI(31 downto 8);
              smooth_active <= '1';
              state         <= RUN_RAMP;
            end if;

          when RUN_RAMP =>
            if tenkhz_trig = '1' then
              raised_cos <= (cos + to_signed(2**20, cos'length)) srl 1;
              rampout_wdiff <= (resize(new_setpt_lat, 24) - resize(old_setpt, 24))
                               * raised_cos;
              rampout_fp <= old_setpt + rampout_wdiff(43 downto 20);
              rampout <= rampout_fp(19 downto 0);

              if last_point = '1' then
                state <= IDLE;
              end if;

              if phase > 0 then
                phase <= (others => '0');
                last_point <= '1';
              else
                phase <= phase + phase_inc_lat;
                phase_out <= phase(31 downto 8);
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;        
          
          
          
  


 
